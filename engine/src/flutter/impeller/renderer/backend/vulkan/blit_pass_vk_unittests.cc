// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <functional>

#include "flutter/testing/testing.h"
#include "fml/macros.h"
#include "impeller/core/device_buffer_descriptor.h"
#include "impeller/renderer/backend/vulkan/blit_pass_vk.h"
#include "impeller/renderer/backend/vulkan/command_buffer_vk.h"
#include "impeller/renderer/backend/vulkan/test/mock_vulkan.h"

namespace impeller {

TEST(BlitPassVKTest, MipmapGenerationTransitionsAllLevelsCorrectly) {
  auto context = testing::MockVulkanContextBuilder().Build();
  ASSERT_TRUE(context->IsValid());

  auto cmd_buffer = context->CreateCommandBuffer();
  ASSERT_TRUE(cmd_buffer);
  auto blit_pass = cmd_buffer->CreateBlitPass();
  ASSERT_TRUE(blit_pass);

  auto vk_blit_pass = reinterpret_cast<BlitPassVK*>(blit_pass.get());
  auto vk_cmd_buffer = reinterpret_cast<CommandBufferVK*>(cmd_buffer.get());

  TextureDescriptor desc;
  desc.size = ISize(100, 65);
  desc.format = PixelFormat::kR8G8B8A8UNormInt;
  desc.mip_count = 6;
  auto texture = context->GetResourceAllocator()->CreateTexture(desc);
  ASSERT_TRUE(texture);

  ASSERT_TRUE(vk_blit_pass->OnGenerateMipmapCommand(texture, "TestMipmap"));

  auto& barriers =
      testing::GetImageMemoryBarriers(vk_cmd_buffer->GetCommandBuffer());

  ASSERT_EQ(barriers.size(), 8u);

  EXPECT_EQ(barriers[0].oldLayout, VK_IMAGE_LAYOUT_UNDEFINED);
  EXPECT_EQ(barriers[0].newLayout, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
  EXPECT_EQ(barriers[0].subresourceRange.baseMipLevel, 0u);
  EXPECT_EQ(barriers[0].subresourceRange.levelCount, 6u);

  for (uint32_t i = 1; i < 7; ++i) {
    EXPECT_EQ(barriers[i].oldLayout, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL) << i;
    EXPECT_EQ(barriers[i].newLayout, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL) << i;
    EXPECT_EQ(barriers[i].subresourceRange.baseMipLevel, i - 1) << i;
    EXPECT_EQ(barriers[i].subresourceRange.levelCount, 1u) << i;
  }

  EXPECT_EQ(barriers[7].oldLayout, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
  EXPECT_EQ(barriers[7].newLayout, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL);
  EXPECT_EQ(barriers[7].subresourceRange.baseMipLevel, 0u);
  EXPECT_EQ(barriers[7].subresourceRange.levelCount, 6u);
}

TEST(BlitPassVKTest, MipmapGenerationInitialBarrierAllowsTransferWrites) {
  auto context = testing::MockVulkanContextBuilder().Build();
  ASSERT_TRUE(context->IsValid());

  auto cmd_buffer = context->CreateCommandBuffer();
  ASSERT_TRUE(cmd_buffer);
  auto blit_pass = cmd_buffer->CreateBlitPass();
  ASSERT_TRUE(blit_pass);

  auto vk_cmd_buffer = static_cast<CommandBufferVK*>(cmd_buffer.get());

  TextureDescriptor desc;
  desc.size = ISize(100, 65);
  desc.format = PixelFormat::kR8G8B8A8UNormInt;
  desc.mip_count = 6;
  auto texture = context->GetResourceAllocator()->CreateTexture(desc);
  ASSERT_TRUE(texture);

  ASSERT_TRUE(blit_pass->GenerateMipmap(texture, "TestMipmap"));

  auto& barriers =
      testing::GetImageMemoryBarriers(vk_cmd_buffer->GetCommandBuffer());
  ASSERT_FALSE(barriers.empty());

  // The first barrier moves every level to TransferDst. The blits that follow
  // write levels 1..N in that layout, so the barrier must make them visible to
  // transfer writes, not reads.
  const auto& initial = barriers[0];
  EXPECT_EQ(initial.newLayout, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
  EXPECT_EQ(initial.subresourceRange.baseMipLevel, 0u);
  EXPECT_EQ(initial.subresourceRange.levelCount, 6u);
  EXPECT_EQ(initial.dstAccessMask,
            static_cast<VkAccessFlags>(VK_ACCESS_TRANSFER_WRITE_BIT));
}

// Vertex shaders sample textures too (for example skinning joint matrices), so
// every blit that leaves a texture readable by shaders must make its writes
// visible to the vertex stage and not only the fragment stage.
TEST(BlitPassVKTest, ShaderReadTransitionsIncludeVertexStage) {
  auto context = testing::MockVulkanContextBuilder().Build();
  ASSERT_TRUE(context->IsValid());
  auto allocator = context->GetResourceAllocator();

  TextureDescriptor desc;
  desc.size = ISize(4, 4);
  desc.format = PixelFormat::kR8G8B8A8UNormInt;
  desc.mip_count = 2;
  auto texture = allocator->CreateTexture(desc);
  ASSERT_TRUE(texture);
  auto other_texture = allocator->CreateTexture(desc);
  ASSERT_TRUE(other_texture);

  const size_t buffer_size = desc.GetByteSizeOfBaseMipLevel();
  std::shared_ptr<DeviceBuffer> buffer =
      allocator->CreateBuffer(DeviceBufferDescriptor{
          .storage_mode = StorageMode::kDevicePrivate,
          .size = buffer_size,
      });
  ASSERT_TRUE(buffer);

  auto expect_vertex_visible = [&](const char* name,
                                   const std::function<bool(BlitPass&)>& blit) {
    auto cmd_buffer = context->CreateCommandBuffer();
    ASSERT_TRUE(cmd_buffer) << name;
    auto blit_pass = cmd_buffer->CreateBlitPass();
    ASSERT_TRUE(blit_pass) << name;
    ASSERT_TRUE(blit(*blit_pass)) << name;

    auto vk_cmd_buffer = CommandBufferVK::Cast(*cmd_buffer).GetCommandBuffer();
    const auto& barriers = testing::GetImageMemoryBarriers(vk_cmd_buffer);
    const auto& stages = testing::GetPipelineBarrierStages(vk_cmd_buffer);
    ASSERT_FALSE(barriers.empty()) << name;
    ASSERT_FALSE(stages.empty()) << name;

    // The last barrier transitions the written texture to shader read.
    EXPECT_EQ(barriers.back().newLayout,
              VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
        << name;
    EXPECT_TRUE(barriers.back().dstAccessMask & VK_ACCESS_SHADER_READ_BIT)
        << name;
    EXPECT_TRUE(stages.back().dst_stage_mask &
                VK_PIPELINE_STAGE_VERTEX_SHADER_BIT)
        << name;
    EXPECT_TRUE(stages.back().dst_stage_mask &
                VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT)
        << name;
  };

  expect_vertex_visible("CopyBufferToTexture", [&](BlitPass& pass) {
    return pass.AddCopy(BufferView(buffer, Range(0, buffer_size)), texture);
  });
  expect_vertex_visible("CopyTextureToTexture", [&](BlitPass& pass) {
    return pass.AddCopy(texture, other_texture);
  });
  expect_vertex_visible("ResizeTexture", [&](BlitPass& pass) {
    return pass.ResizeTexture(texture, other_texture);
  });
  expect_vertex_visible("ConvertTextureToShaderRead", [&](BlitPass& pass) {
    return pass.ConvertTextureToShaderRead(texture);
  });
  expect_vertex_visible("GenerateMipmap", [&](BlitPass& pass) {
    return pass.GenerateMipmap(texture, "TestMipmap");
  });
}

}  // namespace impeller
