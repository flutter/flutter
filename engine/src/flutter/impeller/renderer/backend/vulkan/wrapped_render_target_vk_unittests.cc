// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <algorithm>

#include "flutter/testing/testing.h"  // IWYU pragma: keep
#include "gtest/gtest.h"
#include "impeller/renderer/backend/vulkan/test/mock_vulkan.h"
#include "impeller/renderer/backend/vulkan/texture_vk.h"
#include "impeller/renderer/backend/vulkan/texture_wrapper_vk.h"
#include "impeller/renderer/backend/vulkan/wrapped_render_target_vk.h"

namespace impeller {
namespace testing {

namespace {

TextureDescriptor ImageDescriptor() {
  TextureDescriptor desc;
  desc.format = PixelFormat::kR8G8B8A8UNormInt;
  desc.size = {100, 100};
  desc.storage_mode = StorageMode::kDevicePrivate;
  desc.usage = TextureUsage::kRenderTarget;
  return desc;
}

std::shared_ptr<TextureSourceVK> WrapImage(const ContextVK& context) {
  // The mock device accepts any handle.
  return WrapTextureSourceVK(context, ImageDescriptor(),
                             vk::Image(reinterpret_cast<VkImage>(0x1234)));
}

bool Called(const std::vector<std::string>& functions, const char* name) {
  return std::find(functions.begin(), functions.end(), name) != functions.end();
}

}  // namespace

TEST(WrappedRenderTargetVKTest, ResolvesMSAAIntoTheImage) {
  auto const context = MockVulkanContextBuilder().Build();
  auto transients =
      context->GetSwapchainTransients(ImageDescriptor(), /*enable_msaa=*/true);
  auto image = WrapImage(*context);
  ASSERT_TRUE(image);

  auto target = WrapRenderTargetVK(transients, image, "Test");
  ASSERT_TRUE(target.has_value());

  auto color0 = target->GetColorAttachment(0);
  EXPECT_EQ(color0.texture, transients->GetMSAATexture());
  ASSERT_TRUE(color0.resolve_texture);
  EXPECT_EQ(TextureVK::Cast(*color0.resolve_texture).GetTextureSource(), image);
  EXPECT_EQ(color0.store_action, StoreAction::kMultisampleResolve);
  ASSERT_TRUE(target->GetDepthAttachment().has_value());
  EXPECT_EQ(target->GetDepthAttachment().value().texture,
            transients->GetDepthStencilTexture());
  EXPECT_EQ(target->GetRenderTargetSize(), ISize(100, 100));
}

TEST(WrappedRenderTargetVKTest, RendersStraightIntoTheImageWithoutMSAA) {
  auto const context = MockVulkanContextBuilder().Build();
  auto transients =
      context->GetSwapchainTransients(ImageDescriptor(), /*enable_msaa=*/false);
  auto image = WrapImage(*context);

  auto target = WrapRenderTargetVK(transients, image, "Test");
  ASSERT_TRUE(target.has_value());

  auto color0 = target->GetColorAttachment(0);
  EXPECT_EQ(TextureVK::Cast(*color0.texture).GetTextureSource(), image);
  EXPECT_FALSE(color0.resolve_texture);
  EXPECT_EQ(color0.store_action, StoreAction::kStore);
}

TEST(WrappedRenderTargetVKTest, TakesTransientsFromTheContext) {
  auto const context = MockVulkanContextBuilder().Build();
  auto transients =
      context->GetSwapchainTransients(ImageDescriptor(), /*enable_msaa=*/true);
  auto image = WrapImage(*context);
  ASSERT_TRUE(image);

  auto target = WrapRenderTargetVK(*context, image, "Test");
  ASSERT_TRUE(target.has_value());
  EXPECT_EQ(target->GetColorAttachment(0).texture,
            transients->GetMSAATexture());

  EXPECT_FALSE(WrapRenderTargetVK(*context, nullptr, "Test").has_value());
  context->Shutdown();
  EXPECT_FALSE(WrapRenderTargetVK(*context, image, "Test").has_value());
}

TEST(WrappedRenderTargetVKTest, RefusesMissingInputs) {
  auto const context = MockVulkanContextBuilder().Build();
  auto transients =
      context->GetSwapchainTransients(ImageDescriptor(), /*enable_msaa=*/true);
  auto image = WrapImage(*context);

  EXPECT_FALSE(WrapRenderTargetVK(nullptr, image, "Test").has_value());
  EXPECT_FALSE(WrapRenderTargetVK(transients, nullptr, "Test").has_value());
}

TEST(WrappedRenderTargetVKTest, TransitionSubmitsABarrierToTheLayout) {
  auto const context = MockVulkanContextBuilder().Build();
  std::shared_ptr<Texture> texture =
      std::make_shared<TextureVK>(context, WrapImage(*context));
  TextureVK::Cast(*texture).SetLayoutWithoutEncoding(vk::ImageLayout::eGeneral);

  ASSERT_TRUE(TransitionWrappedImageVK(
      *context, texture, vk::ImageLayout::eColorAttachmentOptimal));
  EXPECT_EQ(TextureVK::Cast(*texture).GetLayout(),
            vk::ImageLayout::eColorAttachmentOptimal);

  auto const called = GetMockVulkanFunctions(context->GetDevice());
  EXPECT_TRUE(Called(*called, "vkCmdPipelineBarrier"));
  EXPECT_TRUE(Called(*called, "vkQueueSubmit"));
}

TEST(WrappedRenderTargetVKTest, TransitionToTheCurrentLayoutSubmitsNothing) {
  auto const context = MockVulkanContextBuilder().Build();
  std::shared_ptr<Texture> texture =
      std::make_shared<TextureVK>(context, WrapImage(*context));
  TextureVK::Cast(*texture).SetLayoutWithoutEncoding(vk::ImageLayout::eGeneral);

  ASSERT_TRUE(
      TransitionWrappedImageVK(*context, texture, vk::ImageLayout::eGeneral));

  auto const called = GetMockVulkanFunctions(context->GetDevice());
  EXPECT_FALSE(Called(*called, "vkCmdPipelineBarrier"));
  EXPECT_FALSE(Called(*called, "vkQueueSubmit"));
}

}  // namespace testing
}  // namespace impeller
