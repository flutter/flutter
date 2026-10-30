// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_CAPABILITIES_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_CAPABILITIES_D3D12_H_

#include "impeller/base/backend_cast.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/capabilities.h"

namespace impeller {

class CapabilitiesD3D12 final
    : public Capabilities,
      public BackendCast<CapabilitiesD3D12, Capabilities> {
 public:
  explicit CapabilitiesD3D12(const ComPtr<ID3D12Device>& device);

  ~CapabilitiesD3D12() override;

  bool IsValid() const;

  /// The offscreen color format the renderer picks for intermediate layers.
  void SetOffscreenFormat(PixelFormat format);

  bool IsWarp() const;

  // |Capabilities|
  bool SupportsOffscreenMSAA() const override;
  bool SupportsImplicitResolvingMSAA() const override;
  bool SupportsSSBO() const override;
  bool SupportsTextureToTextureBlits() const override;
  bool SupportsFramebufferFetch() const override;
  bool SupportsCompute() const override;
  bool SupportsComputeSubgroups() const override;
  bool SupportsReadFromResolve() const override;
  bool SupportsDecalSamplerAddressMode() const override;
  bool SupportsDeviceTransientTextures() const override;
  bool SupportsTriangleFan() const override;
  bool SupportsPrimitiveRestart() const override;
  bool Supports32BitPrimitiveIndices() const override;
  bool SupportsManuallyMippedTextures() const override;
  bool SupportsTextureArrays() const override;
  PixelFormat GetDefaultColorFormat() const override;
  PixelFormat GetDefaultStencilFormat() const override;
  PixelFormat GetDefaultDepthStencilFormat() const override;
  PixelFormat GetDefaultGlyphAtlasFormat() const override;
  ISize GetMaximumRenderPassAttachmentSize() const override;
  bool SupportsExtendedRangeFormats() const override;
  bool SupportsTextureCompression(
      CompressedTextureFamily family) const override;
  bool SupportsFramebufferRenderMipmap() const override;
  uint32_t GetMaxSamplerAnisotropy() const override;
  size_t GetMinimumUniformAlignment() const override;
  size_t GetMinimumStorageBufferAlignment() const override;
  ComputeLimits GetComputeLimits() const override;
  bool NeedsPartitionedHostBuffer() const override;

 private:
  bool is_valid_ = false;
  bool is_warp_ = false;
  bool supports_bc_ = true;
  PixelFormat default_color_format_ = PixelFormat::kB8G8R8A8UNormInt;
  D3D12_RESOURCE_BINDING_TIER binding_tier_ = D3D12_RESOURCE_BINDING_TIER_1;

  CapabilitiesD3D12(const CapabilitiesD3D12&) = delete;
  CapabilitiesD3D12& operator=(const CapabilitiesD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_CAPABILITIES_D3D12_H_
