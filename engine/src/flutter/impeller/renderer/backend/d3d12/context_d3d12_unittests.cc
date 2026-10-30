// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/testing/testing.h"
#include "impeller/core/formats.h"
#include "impeller/renderer/backend/d3d12/context_d3d12.h"
#include "impeller/renderer/backend/d3d12/device_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/texture_d3d12.h"
#include "impeller/renderer/blit_pass.h"
#include "impeller/renderer/command_buffer.h"
#include "impeller/renderer/command_queue.h"
#include "impeller/renderer/render_pass.h"
#include "impeller/renderer/render_target.h"

namespace impeller {
namespace testing {

static std::shared_ptr<ContextD3D12> MakeWarpContext() {
  ContextD3D12::Settings settings;
  settings.use_warp = true;
  settings.enable_validation = true;
  return ContextD3D12::Create(std::move(settings));
}

TEST(ContextD3D12Test, CanCreateOnWarp) {
  ASSERT_TRUE(ContextD3D12::IsAvailable(/*use_warp=*/true));
  auto context = MakeWarpContext();
  ASSERT_TRUE(context);
  ASSERT_TRUE(context->IsValid());
  EXPECT_EQ(context->GetBackendType(), Context::BackendType::kD3D12);
  EXPECT_EQ(context->GetRuntimeStageBackend(), RuntimeStageBackend::kD3D12);
  EXPECT_TRUE(context->GetCapabilitiesD3D12()->IsWarp());
  EXPECT_EQ(context->GetCapabilities()->GetMinimumUniformAlignment(), 256u);
  context->Shutdown();
}

TEST(ContextD3D12Test, HostVisibleBuffersAreMapped) {
  auto context = MakeWarpContext();
  ASSERT_TRUE(context);
  DeviceBufferDescriptor desc;
  desc.storage_mode = StorageMode::kHostVisible;
  desc.size = 1000u;
  auto buffer = context->GetResourceAllocator()->CreateBuffer(desc);
  ASSERT_TRUE(buffer);
  ASSERT_NE(buffer->OnGetContents(), nullptr);
  const uint8_t bytes[] = {1, 2, 3, 4};
  ASSERT_TRUE(buffer->CopyHostBuffer(bytes, Range{0, 4}, 16u));
  EXPECT_EQ(buffer->OnGetContents()[16], 1u);
  EXPECT_EQ(buffer->OnGetContents()[19], 4u);
  EXPECT_EQ(DeviceBufferD3D12::Cast(*buffer).GetHeapType(),
            D3D12_HEAP_TYPE_UPLOAD);

  DeviceBufferDescriptor private_desc;
  private_desc.storage_mode = StorageMode::kDevicePrivate;
  private_desc.size = 64u;
  auto private_buffer =
      context->GetResourceAllocator()->CreateBuffer(private_desc);
  ASSERT_TRUE(private_buffer);
  EXPECT_EQ(private_buffer->OnGetContents(), nullptr);
  context->Shutdown();
}

TEST(ContextD3D12Test, TexturesGetViewsOnDemand) {
  auto context = MakeWarpContext();
  ASSERT_TRUE(context);
  TextureDescriptor desc;
  desc.storage_mode = StorageMode::kDevicePrivate;
  desc.format = PixelFormat::kR8G8B8A8UNormInt;
  desc.size = {64, 32};
  desc.mip_count = 3u;
  desc.usage = TextureUsage::kShaderRead | TextureUsage::kRenderTarget;
  auto texture = context->GetResourceAllocator()->CreateTexture(desc);
  ASSERT_TRUE(texture);
  auto& texture_d3d12 = TextureD3D12::Cast(*texture);
  EXPECT_NE(texture_d3d12.GetRenderTargetView(0u, 0u).ptr, 0u);
  EXPECT_NE(texture_d3d12.GetRenderTargetView(2u, 0u).ptr, 0u);
  EXPECT_NE(texture_d3d12.GetShaderResourceView().ptr, 0u);
  EXPECT_EQ(texture_d3d12.GetSubresourceIndex(2u, 0u), 2u);
  const uint32_t used =
      context->GetShaderResourceViewHeap().GetAllocatedCount();
  texture.reset();
  EXPECT_LT(context->GetShaderResourceViewHeap().GetAllocatedCount(), used);
  context->Shutdown();
}

TEST(ContextD3D12Test, SubmittedCommandBuffersComplete) {
  auto context = MakeWarpContext();
  ASSERT_TRUE(context);
  TextureDescriptor desc;
  desc.storage_mode = StorageMode::kDevicePrivate;
  desc.format = PixelFormat::kB8G8R8A8UNormInt;
  desc.size = {16, 16};
  desc.usage = TextureUsage::kRenderTarget | TextureUsage::kShaderRead;
  auto texture = context->GetResourceAllocator()->CreateTexture(desc);
  ASSERT_TRUE(texture);

  DeviceBufferDescriptor readback_desc;
  readback_desc.storage_mode = StorageMode::kHostVisible;
  readback_desc.readback = true;
  readback_desc.size = 16u * 16u * 4u;
  auto readback = context->GetResourceAllocator()->CreateBuffer(readback_desc);
  ASSERT_TRUE(readback);

  auto command_buffer = context->CreateCommandBuffer();
  ASSERT_TRUE(command_buffer);
  RenderTarget target;
  ColorAttachment color0;
  color0.texture = texture;
  color0.load_action = LoadAction::kClear;
  color0.store_action = StoreAction::kStore;
  color0.clear_color = Color(1.0f, 0.5f, 0.0f, 1.0f);
  target.SetColorAttachment(color0, 0u);
  auto render_pass = command_buffer->CreateRenderPass(target);
  ASSERT_TRUE(render_pass);
  ASSERT_TRUE(render_pass->EncodeCommands());
  auto blit_pass = command_buffer->CreateBlitPass();
  ASSERT_TRUE(blit_pass);
  ASSERT_TRUE(blit_pass->AddCopy(texture, readback));
  ASSERT_TRUE(blit_pass->EncodeCommands());

  bool completed = false;
  ASSERT_TRUE(context->GetCommandQueue()
                  ->Submit({command_buffer},
                           [&](CommandBuffer::Status status) {
                             completed =
                                 status == CommandBuffer::Status::kCompleted;
                           })
                  .ok());
  context->WaitIdle();
  EXPECT_TRUE(completed);
  const uint8_t* pixels = readback->OnGetContents();
  ASSERT_NE(pixels, nullptr);
  // BGRA order.
  EXPECT_EQ(pixels[0], 0u);
  EXPECT_NEAR(pixels[1], 128, 1);
  EXPECT_EQ(pixels[2], 255u);
  EXPECT_EQ(pixels[3], 255u);
  context->Shutdown();
}

}  // namespace testing
}  // namespace impeller
