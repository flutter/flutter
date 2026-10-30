// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/capabilities_d3d12.h"

#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/formats_d3d12.h"

namespace impeller {

static bool FormatSupportsRenderAndSample(const ComPtr<ID3D12Device>& device,
                                          DXGI_FORMAT format) {
  D3D12_FEATURE_DATA_FORMAT_SUPPORT support = {format};
  if (FAILED(device->CheckFeatureSupport(D3D12_FEATURE_FORMAT_SUPPORT, &support,
                                         sizeof(support)))) {
    return false;
  }
  const UINT required = D3D12_FORMAT_SUPPORT1_RENDER_TARGET |
                        D3D12_FORMAT_SUPPORT1_SHADER_SAMPLE |
                        D3D12_FORMAT_SUPPORT1_BLENDABLE;
  return (support.Support1 & required) == required;
}

CapabilitiesD3D12::CapabilitiesD3D12(const ComPtr<ID3D12Device>& device) {
  if (!device) {
    return;
  }

  D3D12_FEATURE_DATA_D3D12_OPTIONS options = {};
  if (FAILED(device->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS, &options,
                                         sizeof(options)))) {
    VALIDATION_LOG << "Could not query D3D12 options.";
    return;
  }
  binding_tier_ = options.ResourceBindingTier;

  // Shader model 5.1 is the floor the HLSL impellerc emits.
  D3D12_FEATURE_DATA_SHADER_MODEL shader_model = {D3D_SHADER_MODEL_5_1};
  if (FAILED(device->CheckFeatureSupport(
          D3D12_FEATURE_SHADER_MODEL, &shader_model, sizeof(shader_model))) ||
      shader_model.HighestShaderModel < D3D_SHADER_MODEL_5_1) {
    VALIDATION_LOG << "The device does not support shader model 5.1.";
    return;
  }

  ComPtr<IDXGIFactory4> factory;
  if (SUCCEEDED(::CreateDXGIFactory2(0, IID_PPV_ARGS(&factory)))) {
    const LUID luid = device->GetAdapterLuid();
    ComPtr<IDXGIAdapter1> adapter;
    if (SUCCEEDED(factory->EnumAdapterByLuid(luid, IID_PPV_ARGS(&adapter)))) {
      DXGI_ADAPTER_DESC1 desc = {};
      if (SUCCEEDED(adapter->GetDesc1(&desc))) {
        is_warp_ = (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) != 0 ||
                   desc.VendorId == 0x1414;
      }
    }
  }

  if (!FormatSupportsRenderAndSample(device, DXGI_FORMAT_B8G8R8A8_UNORM)) {
    // Every feature level 11_0 device supports this, so this is a diagnostic
    // for a broken driver rather than a real path.
    VALIDATION_LOG << "The device cannot render to BGRA8.";
    return;
  }

  D3D12_FEATURE_DATA_FORMAT_SUPPORT bc7 = {DXGI_FORMAT_BC7_UNORM};
  supports_bc_ = SUCCEEDED(device->CheckFeatureSupport(
                     D3D12_FEATURE_FORMAT_SUPPORT, &bc7, sizeof(bc7))) &&
                 (bc7.Support1 & D3D12_FORMAT_SUPPORT1_TEXTURE2D) != 0;

  is_valid_ = true;
}

CapabilitiesD3D12::~CapabilitiesD3D12() = default;

bool CapabilitiesD3D12::IsValid() const {
  return is_valid_;
}

bool CapabilitiesD3D12::IsWarp() const {
  return is_warp_;
}

void CapabilitiesD3D12::SetOffscreenFormat(PixelFormat format) {
  default_color_format_ = format;
}

bool CapabilitiesD3D12::SupportsOffscreenMSAA() const {
  return true;
}

bool CapabilitiesD3D12::SupportsImplicitResolvingMSAA() const {
  return false;
}

bool CapabilitiesD3D12::SupportsSSBO() const {
  return true;
}

bool CapabilitiesD3D12::SupportsTextureToTextureBlits() const {
  return true;
}

bool CapabilitiesD3D12::SupportsFramebufferFetch() const {
  return false;
}

bool CapabilitiesD3D12::SupportsCompute() const {
  // TODO(d3d12): flip on with ComputePassD3D12.
  return false;
}

bool CapabilitiesD3D12::SupportsComputeSubgroups() const {
  // Wave intrinsics need shader model 6, which the d3dcompiler path cannot
  // reach.
  return false;
}

bool CapabilitiesD3D12::SupportsReadFromResolve() const {
  return false;
}

bool CapabilitiesD3D12::SupportsDecalSamplerAddressMode() const {
  return true;
}

bool CapabilitiesD3D12::SupportsDeviceTransientTextures() const {
  return false;
}

bool CapabilitiesD3D12::SupportsTriangleFan() const {
  return false;
}

bool CapabilitiesD3D12::SupportsPrimitiveRestart() const {
  return true;
}

bool CapabilitiesD3D12::Supports32BitPrimitiveIndices() const {
  return true;
}

bool CapabilitiesD3D12::SupportsManuallyMippedTextures() const {
  return true;
}

bool CapabilitiesD3D12::SupportsTextureArrays() const {
  return true;
}

PixelFormat CapabilitiesD3D12::GetDefaultColorFormat() const {
  return default_color_format_;
}

PixelFormat CapabilitiesD3D12::GetDefaultStencilFormat() const {
  return PixelFormat::kD24UnormS8Uint;
}

PixelFormat CapabilitiesD3D12::GetDefaultDepthStencilFormat() const {
  return PixelFormat::kD24UnormS8Uint;
}

PixelFormat CapabilitiesD3D12::GetDefaultGlyphAtlasFormat() const {
  return PixelFormat::kR8UNormInt;
}

ISize CapabilitiesD3D12::GetMaximumRenderPassAttachmentSize() const {
  return ISize{D3D12_REQ_TEXTURE2D_U_OR_V_DIMENSION,
               D3D12_REQ_TEXTURE2D_U_OR_V_DIMENSION};
}

bool CapabilitiesD3D12::SupportsExtendedRangeFormats() const {
  return false;
}

bool CapabilitiesD3D12::SupportsTextureCompression(
    CompressedTextureFamily family) const {
  switch (family) {
    case CompressedTextureFamily::kBC:
      return supports_bc_;
    case CompressedTextureFamily::kETC2:
    case CompressedTextureFamily::kASTC:
    case CompressedTextureFamily::kASTCHDR:
      return false;
  }
  return false;
}

bool CapabilitiesD3D12::SupportsFramebufferRenderMipmap() const {
  return true;
}

uint32_t CapabilitiesD3D12::GetMaxSamplerAnisotropy() const {
  return D3D12_REQ_MAXANISOTROPY;
}

size_t CapabilitiesD3D12::GetMinimumUniformAlignment() const {
  return D3D12_CONSTANT_BUFFER_DATA_PLACEMENT_ALIGNMENT;
}

size_t CapabilitiesD3D12::GetMinimumStorageBufferAlignment() const {
  return D3D12_RAW_UAV_SRV_BYTE_ALIGNMENT;
}

ComputeLimits CapabilitiesD3D12::GetComputeLimits() const {
  ComputeLimits limits;
  limits.max_workgroup_invocations =
      D3D12_CS_THREAD_GROUP_MAX_THREADS_PER_GROUP;
  limits.max_workgroup_size = {D3D12_CS_THREAD_GROUP_MAX_X,
                               D3D12_CS_THREAD_GROUP_MAX_Y,
                               D3D12_CS_THREAD_GROUP_MAX_Z};
  limits.max_workgroup_count = {
      D3D12_CS_DISPATCH_MAX_THREAD_GROUPS_PER_DIMENSION,
      D3D12_CS_DISPATCH_MAX_THREAD_GROUPS_PER_DIMENSION,
      D3D12_CS_DISPATCH_MAX_THREAD_GROUPS_PER_DIMENSION};
  limits.max_shared_memory_size = D3D12_CS_TGSM_REGISTER_COUNT * 4u;
  return limits;
}

bool CapabilitiesD3D12::NeedsPartitionedHostBuffer() const {
  return false;
}

}  // namespace impeller
