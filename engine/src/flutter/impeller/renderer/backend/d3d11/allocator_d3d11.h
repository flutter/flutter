// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_ALLOCATOR_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_ALLOCATOR_D3D11_H_

#include <memory>

#include "impeller/core/allocator.h"
#include "impeller/renderer/backend/d3d11/d3d11.h"

namespace impeller {

class ContextD3D11;

class AllocatorD3D11 final : public Allocator {
 public:
  AllocatorD3D11(std::weak_ptr<ContextD3D11> context,
                 Microsoft::WRL::ComPtr<ID3D11Device> device);

  // |Allocator|
  ~AllocatorD3D11() override;

 private:
  std::weak_ptr<ContextD3D11> context_;
  Microsoft::WRL::ComPtr<ID3D11Device> device_;

  // |Allocator|
  std::shared_ptr<DeviceBuffer> OnCreateBuffer(
      const DeviceBufferDescriptor& desc) override;

  // |Allocator|
  std::shared_ptr<Texture> OnCreateTexture(const TextureDescriptor& desc,
                                           bool threadsafe) override;

  // |Allocator|
  ISize GetMaxTextureSizeSupported() const override;

  AllocatorD3D11(const AllocatorD3D11&) = delete;

  AllocatorD3D11& operator=(const AllocatorD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_ALLOCATOR_D3D11_H_
