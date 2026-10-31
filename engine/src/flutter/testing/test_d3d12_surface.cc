// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/testing/test_d3d12_surface.h"

#include <utility>

#include "flutter/fml/logging.h"

namespace flutter::testing {

constexpr DXGI_FORMAT kSurfaceFormat = DXGI_FORMAT_B8G8R8A8_UNORM;

std::unique_ptr<TestD3D12Surface> TestD3D12Surface::Create(
    fml::RefPtr<TestD3D12Context> context,
    const DlISize& surface_size) {
  if (!context || !context->IsValid()) {
    FML_LOG(ERROR) << "Cannot create a surface without a valid context.";
    return nullptr;
  }
  auto texture = context->CreateTexture(surface_size, kSurfaceFormat,
                                        /*render_target=*/true);
  if (!texture) {
    return nullptr;
  }
  return std::unique_ptr<TestD3D12Surface>(
      new TestD3D12Surface(std::move(context), std::move(texture)));
}

TestD3D12Surface::TestD3D12Surface(
    fml::RefPtr<TestD3D12Context> context,
    Microsoft::WRL::ComPtr<ID3D12Resource> texture)
    : context_(std::move(context)), texture_(std::move(texture)) {}

TestD3D12Surface::~TestD3D12Surface() = default;

bool TestD3D12Surface::IsValid() const {
  return texture_ != nullptr;
}

ID3D12Resource* TestD3D12Surface::GetTexture() const {
  return texture_.Get();
}

DXGI_FORMAT TestD3D12Surface::GetFormat() const {
  return kSurfaceFormat;
}

sk_sp<SkImage> TestD3D12Surface::GetSurfaceSnapshot() {
  return context_->ReadbackTexture(texture_.Get());
}

}  // namespace flutter::testing
