// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <algorithm>
#include <memory>
#include "flutter/testing/testing.h"  // IWYU pragma: keep
#include "fml/synchronization/count_down_latch.h"
#include "gtest/gtest.h"
#include "impeller/renderer/backend/vulkan/context_vk.h"
#include "impeller/renderer/backend/vulkan/gpu_tracer_vk.h"
#include "impeller/renderer/backend/vulkan/test/mock_vulkan.h"

namespace impeller {
namespace testing {

#ifdef IMPELLER_DEBUG
TEST(GPUTracerVK, CanBeDisabled) {
  auto const context =
      MockVulkanContextBuilder()
          .SetSettingsCallback([](ContextVK::Settings& settings) {
            settings.enable_gpu_tracing = false;
          })
          .Build();
  auto tracer = context->GetGPUTracer();

  ASSERT_FALSE(tracer->IsEnabled());
}

TEST(GPUTracerVK, DisabledFrameCycle) {
  auto const context =
      MockVulkanContextBuilder()
          .SetSettingsCallback([](ContextVK::Settings& settings) {
            settings.enable_gpu_tracing = false;
          })
          .Build();
  auto tracer = context->GetGPUTracer();

  // Check that a repeated frame start/end cycle does not fail any assertions.
  for (int i = 0; i < 2; i++) {
    tracer->MarkFrameStart();
    tracer->MarkFrameEnd();
  }
}

TEST(GPUTracerVK, CanTraceCmdBuffer) {
  auto const context =
      MockVulkanContextBuilder()
          .SetSettingsCallback([](ContextVK::Settings& settings) {
            settings.enable_gpu_tracing = true;
          })
          .Build();
  auto tracer = context->GetGPUTracer();

  ASSERT_TRUE(tracer->IsEnabled());
  tracer->MarkFrameStart();

  auto cmd_buffer = context->CreateCommandBuffer();
  auto blit_pass = cmd_buffer->CreateBlitPass();
  blit_pass->EncodeCommands();

  auto latch = std::make_shared<fml::CountDownLatch>(1u);

  if (!context->GetCommandQueue()
           ->Submit(
               {cmd_buffer},
               [latch](CommandBuffer::Status status) { latch->CountDown(); })
           .ok()) {
    GTEST_FAIL() << "Failed to submit cmd buffer";
  }

  tracer->MarkFrameEnd();
  latch->Wait();

  auto called = GetMockVulkanFunctions(context->GetDevice());
  ASSERT_NE(called, nullptr);
  ASSERT_TRUE(std::find(called->begin(), called->end(), "vkCreateQueryPool") !=
              called->end());
  ASSERT_TRUE(std::find(called->begin(), called->end(),
                        "vkGetQueryPoolResults") != called->end());
}

TEST(GPUTracerVK, DoesNotTraceOutsideOfFrameWorkload) {
  auto const context =
      MockVulkanContextBuilder()
          .SetSettingsCallback([](ContextVK::Settings& settings) {
            settings.enable_gpu_tracing = true;
          })
          .Build();
  auto tracer = context->GetGPUTracer();

  ASSERT_TRUE(tracer->IsEnabled());

  auto cmd_buffer = context->CreateCommandBuffer();
  auto blit_pass = cmd_buffer->CreateBlitPass();
  blit_pass->EncodeCommands();

  auto latch = std::make_shared<fml::CountDownLatch>(1u);
  if (!context->GetCommandQueue()
           ->Submit(
               {cmd_buffer},
               [latch](CommandBuffer::Status status) { latch->CountDown(); })
           .ok()) {
    GTEST_FAIL() << "Failed to submit cmd buffer";
  }

  latch->Wait();

  auto called = GetMockVulkanFunctions(context->GetDevice());

  ASSERT_NE(called, nullptr);
  ASSERT_TRUE(std::find(called->begin(), called->end(),
                        "vkGetQueryPoolResults") == called->end());
}

// This cmd buffer starts when there is a frame but finishes when there is none.
// This should result in the same recorded work.
TEST(GPUTracerVK, TracesWithPartialFrameOverlap) {
  auto const context =
      MockVulkanContextBuilder()
          .SetSettingsCallback([](ContextVK::Settings& settings) {
            settings.enable_gpu_tracing = true;
          })
          .Build();
  auto tracer = context->GetGPUTracer();

  ASSERT_TRUE(tracer->IsEnabled());
  tracer->MarkFrameStart();

  auto cmd_buffer = context->CreateCommandBuffer();
  auto blit_pass = cmd_buffer->CreateBlitPass();
  blit_pass->EncodeCommands();

  auto latch = std::make_shared<fml::CountDownLatch>(1u);
  if (!context->GetCommandQueue()
           ->Submit(
               {cmd_buffer},
               [latch](CommandBuffer::Status status) { latch->CountDown(); })
           .ok()) {
    GTEST_FAIL() << "Failed to submit cmd buffer";
  }
  tracer->MarkFrameEnd();

  latch->Wait();

  auto called = GetMockVulkanFunctions(context->GetDevice());
  ASSERT_NE(called, nullptr);
  ASSERT_TRUE(std::find(called->begin(), called->end(), "vkCreateQueryPool") !=
              called->end());
  ASSERT_TRUE(std::find(called->begin(), called->end(),
                        "vkGetQueryPoolResults") != called->end());
}

TEST(GPUTracerVK, RecordCmdBufferEndWritesToProbesOwnState) {
  auto const context =
      MockVulkanContextBuilder()
          .SetSettingsCallback([](ContextVK::Settings& settings) {
            settings.enable_gpu_tracing = true;
          })
          .Build();
  auto tracer = context->GetGPUTracer();
  ASSERT_TRUE(tracer->IsEnabled());

  // Start frame 0 and create a command buffer in state 0.
  tracer->MarkFrameStart();
  auto cmd_buffer = context->CreateCommandBuffer();
  auto blit_pass = cmd_buffer->CreateBlitPass();
  blit_pass->EncodeCommands();
  tracer->MarkFrameEnd();

  // Start frame 1 before ending frame 0's command buffer. EndCommandBuffer
  // must write its end timestamp to state 0 (the probe's own state), not
  // state 1.
  tracer->MarkFrameStart();
  auto latch = std::make_shared<fml::CountDownLatch>(1u);
  ASSERT_TRUE(
      context->GetCommandQueue()
          ->Submit({cmd_buffer},
                   [latch](CommandBuffer::Status) { latch->CountDown(); })
          .ok());
  tracer->MarkFrameEnd();

  latch->Wait();

  auto called = GetMockVulkanFunctions(context->GetDevice());
  ASSERT_NE(called, nullptr);
  EXPECT_EQ(std::count(called->begin(), called->end(), "vkGetQueryPoolResults"),
            1);
  EXPECT_EQ(GetQueryPoolResultCounts(context->GetDevice()),
            std::vector<uint32_t>({2}));
}

TEST(GPUTracerVK, RecordCmdBufferEndWritesBetweenFrames) {
  auto const context =
      MockVulkanContextBuilder()
          .SetSettingsCallback([](ContextVK::Settings& settings) {
            settings.enable_gpu_tracing = true;
          })
          .Build();
  auto tracer = context->GetGPUTracer();
  ASSERT_TRUE(tracer->IsEnabled());

  // Start frame 0, create a command buffer, and close frame 0 before ending it.
  tracer->MarkFrameStart();
  auto cmd_buffer = context->CreateCommandBuffer();
  auto blit_pass = cmd_buffer->CreateBlitPass();
  blit_pass->EncodeCommands();
  tracer->MarkFrameEnd();

  // Submit between frames (in_frame_ == false). EndCommandBuffer must still
  // record its end timestamp into state 0.
  auto latch = std::make_shared<fml::CountDownLatch>(1u);
  ASSERT_TRUE(
      context->GetCommandQueue()
          ->Submit({cmd_buffer},
                   [latch](CommandBuffer::Status) { latch->CountDown(); })
          .ok());
  latch->Wait();

  EXPECT_EQ(GetQueryPoolResultCounts(context->GetDevice()),
            std::vector<uint32_t>({2}));
}

static void FlushFenceWaiter(const std::shared_ptr<ContextVK>& context) {
  for (int i = 0; i < 2; ++i) {
    auto latch = std::make_shared<fml::CountDownLatch>(1u);
    auto flush_cmd = context->CreateCommandBuffer();
    ASSERT_TRUE(
        context->GetCommandQueue()
            ->Submit({flush_cmd},
                     [latch](CommandBuffer::Status) { latch->CountDown(); })
            .ok());
    latch->Wait();
  }
}

TEST(GPUTracerVK, NestedFramesMergeIntoSingleTrace) {
  auto const context =
      MockVulkanContextBuilder()
          .SetSettingsCallback([](ContextVK::Settings& settings) {
            settings.enable_gpu_tracing = true;
          })
          .Build();
  auto tracer = context->GetGPUTracer();
  ASSERT_TRUE(tracer->IsEnabled());

  // Root surface opens frame.
  auto root_scope = tracer->StartFrame();

  // Nested overlay surface opens, encodes, submits, and closes while root is
  // still active (matching HCPP ordering in AndroidExternalViewEmbedder2).
  {
    auto overlay_scope = tracer->StartFrame();
    auto overlay_cmd = context->CreateCommandBuffer();
    {
      auto blit = overlay_cmd->CreateBlitPass();
      blit->EncodeCommands();
    }
    auto overlay_latch = std::make_shared<fml::CountDownLatch>(1u);
    ASSERT_TRUE(context->GetCommandQueue()
                    ->Submit({overlay_cmd},
                             [overlay_latch](CommandBuffer::Status) {
                               overlay_latch->CountDown();
                             })
                    .ok());
    overlay_latch->Wait();
    overlay_scope.End();
  }

  // Overlay finished, but root is still open so no readback should occur yet.
  EXPECT_TRUE(GetQueryPoolResultCounts(context->GetDevice()).empty());

  // Root encodes and submits after overlay closes. Without reference counting,
  // root_cmd would not be traced at all.
  auto root_cmd = context->CreateCommandBuffer();
  {
    auto blit = root_cmd->CreateBlitPass();
    blit->EncodeCommands();
  }
  auto root_latch = std::make_shared<fml::CountDownLatch>(1u);
  ASSERT_TRUE(context->GetCommandQueue()
                  ->Submit({root_cmd},
                           [root_latch](CommandBuffer::Status) {
                             root_latch->CountDown();
                           })
                  .ok());
  root_latch->Wait();
  root_scope.End();
  FlushFenceWaiter(context);

  // Both surfaces merged into one traced frame (2 start + 2 end timestamps).
  EXPECT_EQ(GetQueryPoolResultCounts(context->GetDevice()),
            std::vector<uint32_t>({4u}));
}

TEST(GPUTracerVK, EarlyFenceCompleteDefersReadbackUntilFrameEnd) {
  auto const context =
      MockVulkanContextBuilder()
          .SetSettingsCallback([](ContextVK::Settings& settings) {
            settings.enable_gpu_tracing = true;
          })
          .Build();
  auto tracer = context->GetGPUTracer();
  ASSERT_TRUE(tracer->IsEnabled());

  auto scope = tracer->StartFrame();
  auto cmd = context->CreateCommandBuffer();
  {
    auto blit = cmd->CreateBlitPass();
    blit->EncodeCommands();
  }
  auto latch = std::make_shared<fml::CountDownLatch>(1u);
  ASSERT_TRUE(
      context->GetCommandQueue()
          ->Submit({cmd},
                   [latch](CommandBuffer::Status) { latch->CountDown(); })
          .ok());
  latch->Wait();

  // cmd's GPUProbe has already completed, but the frame is still open so
  // readback must remain deferred. Submit a second command buffer in the same
  // frame to verify both accumulate into one readback at MarkFrameEnd.
  {
    auto second_latch = std::make_shared<fml::CountDownLatch>(1u);
    auto second_cmd = context->CreateCommandBuffer();
    EXPECT_TRUE(GetQueryPoolResultCounts(context->GetDevice()).empty());
    ASSERT_TRUE(context->GetCommandQueue()
                    ->Submit({second_cmd},
                             [second_latch](CommandBuffer::Status) {
                               second_latch->CountDown();
                             })
                    .ok());
    second_latch->Wait();
  }

  // Still inside frame, so readback must remain deferred.
  EXPECT_TRUE(GetQueryPoolResultCounts(context->GetDevice()).empty());

  scope.End();
  FlushFenceWaiter(context);

  EXPECT_EQ(GetQueryPoolResultCounts(context->GetDevice()),
            std::vector<uint32_t>({4u}));
}

TEST(GPUTracerVK, WrapAroundResetsFrameEndedState) {
  auto const context =
      MockVulkanContextBuilder()
          .SetSettingsCallback([](ContextVK::Settings& settings) {
            settings.enable_gpu_tracing = true;
          })
          .Build();
  auto tracer = context->GetGPUTracer();
  ASSERT_TRUE(tracer->IsEnabled());

  // Complete 16 frames to wrap trace_states_ back to slot 0 (which previously
  // had frame_ended == true).
  for (int i = 0; i < 16; ++i) {
    auto scope = tracer->StartFrame();
    auto cmd = context->CreateCommandBuffer();
    auto latch = std::make_shared<fml::CountDownLatch>(1u);
    ASSERT_TRUE(
        context->GetCommandQueue()
            ->Submit({cmd},
                     [latch](CommandBuffer::Status) { latch->CountDown(); })
            .ok());
    latch->Wait();
    scope.End();
    FlushFenceWaiter(context);
  }
  ASSERT_EQ(GetQueryPoolResultCounts(context->GetDevice()).size(), 16u);

  // Frame 17 reuses slot 0. If frame_ended were stale (still true), completing
  // cmd1 before MarkFrameEnd would trigger premature readback with only 2
  // timestamps instead of waiting for cmd2 and MarkFrameEnd.
  auto scope = tracer->StartFrame();
  auto cmd1 = context->CreateCommandBuffer();
  auto latch1 = std::make_shared<fml::CountDownLatch>(1u);
  ASSERT_TRUE(
      context->GetCommandQueue()
          ->Submit({cmd1},
                   [latch1](CommandBuffer::Status) { latch1->CountDown(); })
          .ok());
  latch1->Wait();

  // Submit a second command buffer in the same frame so cmd1's GPUProbe has
  // definitely been destroyed by FenceWaiterVK while frame 17 is still open.
  auto cmd2 = context->CreateCommandBuffer();
  auto latch2 = std::make_shared<fml::CountDownLatch>(1u);
  ASSERT_TRUE(
      context->GetCommandQueue()
          ->Submit({cmd2},
                   [latch2](CommandBuffer::Status) { latch2->CountDown(); })
          .ok());
  latch2->Wait();

  EXPECT_EQ(GetQueryPoolResultCounts(context->GetDevice()).size(), 16u);

  scope.End();
  FlushFenceWaiter(context);

  auto counts = GetQueryPoolResultCounts(context->GetDevice());
  ASSERT_EQ(counts.size(), 17u);
  EXPECT_EQ(counts.back(), 4u);
}

TEST(GPUTracerVK, FrameScopeClosesOnDestructionAndEndIsIdempotent) {
  auto const context =
      MockVulkanContextBuilder()
          .SetSettingsCallback([](ContextVK::Settings& settings) {
            settings.enable_gpu_tracing = true;
          })
          .Build();
  auto tracer = context->GetGPUTracer();
  ASSERT_TRUE(tracer->IsEnabled());

  // Unsubmitted scope destroyed without calling End() must close the frame.
  {
    auto dropped_scope = tracer->StartFrame();
  }

  // Idempotent End() followed by destruction must not underflow active_frames_.
  {
    auto scope = tracer->StartFrame();
    auto cmd = context->CreateCommandBuffer();
    auto latch = std::make_shared<fml::CountDownLatch>(1u);
    ASSERT_TRUE(
        context->GetCommandQueue()
            ->Submit({cmd},
                     [latch](CommandBuffer::Status) { latch->CountDown(); })
            .ok());
    latch->Wait();
    scope.End();
    scope.End();
  }

  FlushFenceWaiter(context);
  EXPECT_EQ(GetQueryPoolResultCounts(context->GetDevice()),
            std::vector<uint32_t>({2u}));
}

#endif  // IMPELLER_DEBUG

}  // namespace testing
}  // namespace impeller
