// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/windows/d3d12/manager.h"

#include <vector>

#include "gtest/gtest.h"

namespace flutter {
namespace testing {

using Microsoft::WRL::ComPtr;

namespace {

std::unique_ptr<d3d12::Manager> CreateWarpManager() {
  return d3d12::Manager::Create(d3d12::GpuPreference::NoPreference,
                                /*use_warp=*/true,
                                /*enable_debug_layer=*/false);
}

}  // namespace

TEST(D3D12ManagerTest, CreatesWarpDevice) {
  auto manager = CreateWarpManager();
  ASSERT_NE(manager, nullptr);
  EXPECT_TRUE(manager->IsValid());
  EXPECT_TRUE(manager->is_warp());
  EXPECT_NE(manager->device(), nullptr);
  EXPECT_NE(manager->queue(), nullptr);
  EXPECT_NE(manager->factory(), nullptr);

  ComPtr<IDXGIAdapter> adapter;
  ASSERT_TRUE(manager->GetAdapter(&adapter));
  DXGI_ADAPTER_DESC desc = {};
  ASSERT_HRESULT_SUCCEEDED(adapter->GetDesc(&desc));
  // The software adapter has a well known vendor id.
  EXPECT_EQ(desc.VendorId, 0x1414u);
}

TEST(D3D12ManagerTest, CreatesHardwareDeviceOrNothing) {
  auto manager = d3d12::Manager::Create(d3d12::GpuPreference::NoPreference,
                                        /*use_warp=*/false,
                                        /*enable_debug_layer=*/false);
  if (!manager) {
    GTEST_SKIP() << "No hardware adapter supports Direct3D 12.";
  }
  EXPECT_TRUE(manager->IsValid());
  EXPECT_FALSE(manager->is_warp());
}

TEST(D3D12ManagerTest, UploadsPixels) {
  auto manager = CreateWarpManager();
  ASSERT_NE(manager, nullptr);

  auto texture = manager->CreateTexture(4u, 3u, DXGI_FORMAT_R8G8B8A8_UNORM,
                                        /*render_target=*/false);
  ASSERT_NE(texture, nullptr);
  const D3D12_RESOURCE_DESC desc = texture->GetDesc();
  EXPECT_EQ(desc.Width, 4u);
  EXPECT_EQ(desc.Height, 3u);
  EXPECT_TRUE(desc.Flags & D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS);

  std::vector<uint8_t> pixels(4u * 3u * 4u, 0x7f);
  EXPECT_TRUE(
      manager->UploadPixels(texture.Get(), pixels.data(), 4u * 4u, 4u, 3u));
  // A buffer of the wrong size is refused.
  EXPECT_FALSE(
      manager->UploadPixels(texture.Get(), pixels.data(), 4u * 4u, 5u, 3u));
}

TEST(D3D12ManagerTest, RenderTargetTexturesAreRenderable) {
  auto manager = CreateWarpManager();
  ASSERT_NE(manager, nullptr);

  auto texture = manager->CreateTexture(8u, 8u, DXGI_FORMAT_B8G8R8A8_UNORM,
                                        /*render_target=*/true);
  ASSERT_NE(texture, nullptr);
  EXPECT_TRUE(texture->GetDesc().Flags &
              D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET);
  EXPECT_TRUE(manager->WaitIdle());
}

TEST(D3D12ManagerTest, CreatesD3D11On12Device) {
  auto manager = CreateWarpManager();
  ASSERT_NE(manager, nullptr);

  ComPtr<ID3D11Device> device;
  ComPtr<ID3D11DeviceContext> context;
  ComPtr<ID3D11On12Device> on12;
  ASSERT_TRUE(manager->GetD3D11On12(&device, &context, &on12));
  EXPECT_NE(device, nullptr);
  EXPECT_NE(context, nullptr);
  EXPECT_NE(on12, nullptr);

  // The layered device is created once.
  ComPtr<ID3D11Device> again;
  ASSERT_TRUE(manager->GetD3D11On12(&again, nullptr, nullptr));
  EXPECT_EQ(device.Get(), again.Get());
}

}  // namespace testing
}  // namespace flutter
