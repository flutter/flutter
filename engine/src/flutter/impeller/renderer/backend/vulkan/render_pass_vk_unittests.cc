// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <algorithm>
#include <string_view>

#include "flutter/testing/testing.h"  // IWYU pragma: keep
#include "gtest/gtest.h"
#include "impeller/base/validation.h"
#include "impeller/core/formats.h"
#include "impeller/core/texture_descriptor.h"
#include "impeller/renderer/backend/vulkan/command_buffer_vk.h"
#include "impeller/renderer/backend/vulkan/render_pass_builder_vk.h"
#include "impeller/renderer/backend/vulkan/render_pass_vk.h"
#include "impeller/renderer/backend/vulkan/test/mock_vulkan.h"
#include "impeller/renderer/render_target.h"
#include "vulkan/vulkan_enums.hpp"

namespace impeller {
namespace testing {

namespace {

std::shared_ptr<Texture> CreateAttachmentTexture(const Context& context,
                                                 PixelFormat format) {
  TextureDescriptor desc;
  desc.storage_mode = StorageMode::kDevicePrivate;
  desc.format = format;
  desc.size = {4, 4};
  desc.usage = TextureUsage::kRenderTarget | TextureUsage::kShaderRead;
  return context.GetResourceAllocator()->CreateTexture(desc);
}

RenderTarget CreateTarget(const std::shared_ptr<Texture>& color,
                          LoadAction load_action,
                          const std::shared_ptr<Texture>& depth = nullptr) {
  RenderTarget target;
  ColorAttachment color0;
  color0.texture = color;
  color0.load_action = load_action;
  color0.store_action = StoreAction::kStore;
  target.SetColorAttachment(color0, 0u);
  if (depth) {
    DepthAttachment depth_attachment;
    depth_attachment.texture = depth;
    depth_attachment.load_action = LoadAction::kClear;
    depth_attachment.store_action = StoreAction::kDontCare;
    target.SetDepthAttachment(depth_attachment);
  }
  return target;
}

size_t CountCalls(const ContextVK& context, std::string_view name) {
  auto called_functions = GetMockVulkanFunctions(context.GetDevice());
  return std::count(called_functions->begin(), called_functions->end(), name);
}

/// Begins a render pass into `target` on a command buffer of its own, and
/// releases both, so the pass holds no reference to the target's textures.
bool BeginRenderPass(const ContextVK& context, const RenderTarget& target) {
  std::shared_ptr<CommandBuffer> cmd_buffer = context.CreateCommandBuffer();
  return cmd_buffer->CreateRenderPass(target) != nullptr;
}

}  // namespace

// https://github.com/flutter/flutter/issues/193804
TEST(RenderPassVK, LoadPassAfterClearPassGetsItsOwnRenderPass) {
  std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
  std::shared_ptr<Texture> color = CreateAttachmentTexture(
      *context, context->GetCapabilities()->GetDefaultColorFormat());
  ASSERT_TRUE(color);

  const size_t render_passes = CountCalls(*context, "vkCreateRenderPass");
  const size_t framebuffers = CountCalls(*context, "vkCreateFramebuffer");

  ASSERT_TRUE(
      BeginRenderPass(*context, CreateTarget(color, LoadAction::kClear)));
  ASSERT_TRUE(
      BeginRenderPass(*context, CreateTarget(color, LoadAction::kLoad)));

  // The load pass must not reuse the clear pass's render pass, but both
  // passes are compatible and share one framebuffer.
  EXPECT_EQ(CountCalls(*context, "vkCreateRenderPass"), render_passes + 2);
  EXPECT_EQ(CountCalls(*context, "vkCreateFramebuffer"), framebuffers + 1);

  // Another clear pass reuses the first render pass.
  ASSERT_TRUE(
      BeginRenderPass(*context, CreateTarget(color, LoadAction::kClear)));
  EXPECT_EQ(CountCalls(*context, "vkCreateRenderPass"), render_passes + 2);
  EXPECT_EQ(CountCalls(*context, "vkCreateFramebuffer"), framebuffers + 1);
}

// https://github.com/flutter/flutter/issues/192538
TEST(RenderPassVK, PassWithADifferentDepthAttachmentGetsItsOwnFramebuffer) {
  std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
  const PixelFormat depth_format =
      context->GetCapabilities()->GetDefaultDepthStencilFormat();
  std::shared_ptr<Texture> color = CreateAttachmentTexture(
      *context, context->GetCapabilities()->GetDefaultColorFormat());
  std::shared_ptr<Texture> depth_a =
      CreateAttachmentTexture(*context, depth_format);
  std::shared_ptr<Texture> depth_b =
      CreateAttachmentTexture(*context, depth_format);
  ASSERT_TRUE(color && depth_a && depth_b);

  const size_t render_passes = CountCalls(*context, "vkCreateRenderPass");
  const size_t framebuffers = CountCalls(*context, "vkCreateFramebuffer");

  ASSERT_TRUE(BeginRenderPass(
      *context, CreateTarget(color, LoadAction::kClear, depth_a)));
  ASSERT_TRUE(BeginRenderPass(
      *context, CreateTarget(color, LoadAction::kClear, depth_b)));
  EXPECT_EQ(CountCalls(*context, "vkCreateFramebuffer"), framebuffers + 2);

  // Both framebuffers stay cached, and the render pass is shared.
  ASSERT_TRUE(BeginRenderPass(
      *context, CreateTarget(color, LoadAction::kClear, depth_a)));
  ASSERT_TRUE(BeginRenderPass(
      *context, CreateTarget(color, LoadAction::kClear, depth_b)));
  EXPECT_EQ(CountCalls(*context, "vkCreateFramebuffer"), framebuffers + 2);
  EXPECT_EQ(CountCalls(*context, "vkCreateRenderPass"), render_passes + 1);
}

// https://github.com/flutter/flutter/issues/192538
TEST(RenderPassVK, ReleasedAttachmentIsNotMatchedAgain) {
  std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
  const PixelFormat depth_format =
      context->GetCapabilities()->GetDefaultDepthStencilFormat();
  std::shared_ptr<Texture> color = CreateAttachmentTexture(
      *context, context->GetCapabilities()->GetDefaultColorFormat());
  std::shared_ptr<Texture> depth =
      CreateAttachmentTexture(*context, depth_format);
  ASSERT_TRUE(color && depth);

  const size_t framebuffers = CountCalls(*context, "vkCreateFramebuffer");

  ASSERT_TRUE(BeginRenderPass(*context,
                              CreateTarget(color, LoadAction::kClear, depth)));
  depth.reset();

  // A new depth texture, possibly at the released one's address, must not
  // pick up the framebuffer that viewed the released one.
  depth = CreateAttachmentTexture(*context, depth_format);
  ASSERT_TRUE(depth);
  ASSERT_TRUE(BeginRenderPass(*context,
                              CreateTarget(color, LoadAction::kClear, depth)));
  EXPECT_EQ(CountCalls(*context, "vkCreateFramebuffer"), framebuffers + 2);
}

// https://github.com/flutter/flutter/issues/192535
TEST(RenderPassVK, RenderTargetWithoutColorAttachmentIsRejected) {
  std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
  std::shared_ptr<Texture> depth = CreateAttachmentTexture(
      *context, context->GetCapabilities()->GetDefaultDepthStencilFormat());
  ASSERT_TRUE(depth);

  RenderTarget target;
  DepthAttachment depth_attachment;
  depth_attachment.texture = depth;
  depth_attachment.load_action = LoadAction::kClear;
  depth_attachment.store_action = StoreAction::kStore;
  target.SetDepthAttachment(depth_attachment);

  ScopedValidationDisable disable_validation;
  std::shared_ptr<CommandBuffer> cmd_buffer = context->CreateCommandBuffer();
  EXPECT_EQ(cmd_buffer->CreateRenderPass(target), nullptr);
}

TEST(RenderPassVK, DoesNotRedundantlySetStencil) {
  std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
  std::shared_ptr<Context> copy = context;
  auto cmd_buffer = context->CreateCommandBuffer();

  RenderTargetAllocator allocator(context->GetResourceAllocator());
  RenderTarget target = allocator.CreateOffscreenMSAA(*copy.get(), {1, 1}, 1);

  std::shared_ptr<RenderPass> render_pass =
      cmd_buffer->CreateRenderPass(target);

  // Stencil reference set once at buffer start.
  auto called_functions = GetMockVulkanFunctions(context->GetDevice());
  EXPECT_EQ(std::count(called_functions->begin(), called_functions->end(),
                       "vkCmdSetStencilReference"),
            1);

  // Duplicate stencil ref is not replaced.
  render_pass->SetStencilReference(0);
  render_pass->SetStencilReference(0);
  render_pass->SetStencilReference(0);

  called_functions = GetMockVulkanFunctions(context->GetDevice());
  EXPECT_EQ(std::count(called_functions->begin(), called_functions->end(),
                       "vkCmdSetStencilReference"),
            1);

  // Different stencil value is updated.
  render_pass->SetStencilReference(1);
  called_functions = GetMockVulkanFunctions(context->GetDevice());
  EXPECT_EQ(std::count(called_functions->begin(), called_functions->end(),
                       "vkCmdSetStencilReference"),
            2);
}

// Regression guard for the bug where `RenderPassVK::SetViewport` silently
// dropped the user's X and Y offsets and the depth range, only honoring
// width and height.
TEST(RenderPassVK, SetViewportPropagatesAllUserSuppliedFields) {
  std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
  auto cmd_buffer = context->CreateCommandBuffer();

  RenderTargetAllocator allocator(context->GetResourceAllocator());
  RenderTarget target = allocator.CreateOffscreenMSAA(*context, {100, 100},
                                                      /*mip_count=*/1);

  std::shared_ptr<RenderPass> render_pass =
      cmd_buffer->CreateRenderPass(target);

  // The render pass constructor sets an initial full-target viewport. Capture
  // a reference to the recorded viewport list before the user-driven call so
  // we can isolate the call under test.
  VkCommandBuffer raw_cmd_buffer =
      CommandBufferVK::Cast(*cmd_buffer).GetCommandBuffer();
  const std::vector<VkViewport>& recorded =
      GetRecordedViewports(raw_cmd_buffer);
  ASSERT_EQ(recorded.size(), 1u);  // Initial full-target viewport.

  render_pass->SetViewport(Viewport{
      .rect = Rect::MakeXYWH(25, 10, 50, 80),
      .depth_range = DepthRange{.z_near = 0.25f, .z_far = 0.75f},
  });

  ASSERT_EQ(recorded.size(), 2u);
  const VkViewport& vp = recorded[1];
  EXPECT_FLOAT_EQ(vp.x, 25.0f);
  // Y is computed for the negative-height Y-flip: `y + height` of the
  // original rect.
  EXPECT_FLOAT_EQ(vp.y, 90.0f);
  EXPECT_FLOAT_EQ(vp.width, 50.0f);
  EXPECT_FLOAT_EQ(vp.height, -80.0f);
  EXPECT_FLOAT_EQ(vp.minDepth, 0.25f);
  EXPECT_FLOAT_EQ(vp.maxDepth, 0.75f);
}

}  // namespace testing
}  // namespace impeller
