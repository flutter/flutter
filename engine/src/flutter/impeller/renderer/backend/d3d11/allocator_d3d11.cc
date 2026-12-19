// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/allocator_d3d11.h"

#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d11/device_buffer_d3d11.h"
#include "impeller/renderer/backend/d3d11/texture_d3d11.h"

namespace impeller {

AllocatorD3D11::AllocatorD3D11(std::weak_ptr<ContextD3D11> context,
                               Microsoft::WRL::ComPtr<ID3D11Device> device)
    : context_(std::move(context)), device_(std::move(device)) {}

AllocatorD3D11::~AllocatorD3D11() = default;

// |Allocator|
std::shared_ptr<DeviceBuffer> AllocatorD3D11::OnCreateBuffer(
    const DeviceBufferDescriptor& desc) {
  return std::make_shared<DeviceBufferD3D11>(desc, device_);
}

// |Allocator|
std::shared_ptr<Texture> AllocatorD3D11::OnCreateTexture(
    const TextureDescriptor& desc,
    bool threadsafe) {
  // The D3D11 device is free-threaded, so `threadsafe` needs no special
  // handling.
  auto texture = std::make_shared<TextureD3D11>(context_, desc);
  if (!texture->IsValid()) {
    VALIDATION_LOG << "Could not create D3D11 texture.";
    return nullptr;
  }
  return texture;
}

// |Allocator|
ISize AllocatorD3D11::GetMaxTextureSizeSupported() const {
  return ISize{D3D11_REQ_TEXTURE2D_U_OR_V_DIMENSION,
               D3D11_REQ_TEXTURE2D_U_OR_V_DIMENSION};
}

}  // namespace impeller
