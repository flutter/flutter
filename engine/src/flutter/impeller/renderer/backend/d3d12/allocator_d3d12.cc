// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/allocator_d3d12.h"

#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/device_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/formats_d3d12.h"
#include "impeller/renderer/backend/d3d12/texture_d3d12.h"

namespace impeller {

AllocatorD3D12::AllocatorD3D12(std::weak_ptr<Context> context,
                               ComPtr<ID3D12Device> device)
    : context_(std::move(context)), device_(std::move(device)) {}

AllocatorD3D12::~AllocatorD3D12() = default;

bool AllocatorD3D12::IsValid() const {
  return !!device_;
}

ISize AllocatorD3D12::GetMaxTextureSizeSupported() const {
  return ISize{D3D12_REQ_TEXTURE2D_U_OR_V_DIMENSION,
               D3D12_REQ_TEXTURE2D_U_OR_V_DIMENSION};
}

Bytes AllocatorD3D12::DebugGetHeapUsage() const {
  return Bytes{allocated_bytes_.load()};
}

void AllocatorD3D12::DebugTraceMemoryStatistics() const {
#ifdef IMPELLER_DEBUG
  FML_TRACE_COUNTER("flutter", "AllocatorD3D12",
                    reinterpret_cast<int64_t>(this),  // Trace Counter ID
                    "MemoryBudgetUsageMB",
                    static_cast<int64_t>(allocated_bytes_.load() / 1048576u));
#endif  // IMPELLER_DEBUG
}

std::shared_ptr<DeviceBuffer> AllocatorD3D12::OnCreateBuffer(
    const DeviceBufferDescriptor& desc) {
  if (!device_) {
    return nullptr;
  }
  D3D12_HEAP_TYPE heap_type = D3D12_HEAP_TYPE_DEFAULT;
  D3D12_RESOURCE_STATES state = D3D12_RESOURCE_STATE_COMMON;
  D3D12_HEAP_PROPERTIES heap = {};
  if (desc.readback) {
    heap_type = D3D12_HEAP_TYPE_READBACK;
    state = D3D12_RESOURCE_STATE_COPY_DEST;
  } else if (desc.storage_mode == StorageMode::kHostVisible) {
    // Upload heaps are stuck in the generic read state, so a compute shader
    // could never write a host visible buffer. A custom heap in system memory
    // with write back caching is readable and writable on both sides and
    // tracks states like a default heap.
    // TODO(d3d12): measure against an upload heap for the streaming case and
    // split the two once the descriptor says how a buffer is used.
    heap_type = D3D12_HEAP_TYPE_CUSTOM;
    heap.CPUPageProperty = D3D12_CPU_PAGE_PROPERTY_WRITE_BACK;
    heap.MemoryPoolPreference = D3D12_MEMORY_POOL_L0;
  }
  heap.Type = heap_type;

  // Constant buffer views read whole 256 byte chunks, and raw views whole 16
  // byte ones, so pad the allocation to keep the last binding in bounds.
  const uint64_t size =
      ((desc.size == 0u ? 1u : desc.size) +
       (D3D12_CONSTANT_BUFFER_DATA_PLACEMENT_ALIGNMENT - 1u)) &
      ~static_cast<uint64_t>(D3D12_CONSTANT_BUFFER_DATA_PLACEMENT_ALIGNMENT -
                             1u);

  D3D12_RESOURCE_DESC resource_desc = {};
  resource_desc.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
  resource_desc.Width = size;
  resource_desc.Height = 1;
  resource_desc.DepthOrArraySize = 1;
  resource_desc.MipLevels = 1;
  resource_desc.Format = DXGI_FORMAT_UNKNOWN;
  resource_desc.SampleDesc.Count = 1;
  resource_desc.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  resource_desc.Flags = heap_type == D3D12_HEAP_TYPE_READBACK
                            ? D3D12_RESOURCE_FLAG_NONE
                            : D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;

  ComPtr<ID3D12Resource> resource;
  HRESULT result = device_->CreateCommittedResource(
      &heap, D3D12_HEAP_FLAG_NONE, &resource_desc, state, nullptr,
      IID_PPV_ARGS(&resource));
  if (FAILED(result)) {
    VALIDATION_LOG << "Could not create buffer of " << size
                   << " bytes: " << HResultToString(result);
    return nullptr;
  }

  uint8_t* mapped = nullptr;
  if (heap_type != D3D12_HEAP_TYPE_DEFAULT) {
    // Both heaps here are write back, so the whole buffer may be read through
    // the pointer. Nothing is written back on unmap.
    void* data = nullptr;
    result = resource->Map(0, nullptr, &data);
    if (FAILED(result)) {
      VALIDATION_LOG << "Could not map buffer: " << HResultToString(result);
      return nullptr;
    }
    mapped = static_cast<uint8_t*>(data);
  }

  allocated_bytes_ += size;
  return std::make_shared<DeviceBufferD3D12>(desc, std::move(resource),
                                             heap_type, mapped, state);
}

std::shared_ptr<Texture> AllocatorD3D12::OnCreateTexture(
    const TextureDescriptor& desc,
    bool threadsafe) {
  if (!device_) {
    return nullptr;
  }
  const DXGI_FORMAT format = ToDXGIFormat(desc.format);
  if (format == DXGI_FORMAT_UNKNOWN) {
    VALIDATION_LOG << "Unsupported pixel format for D3D12: "
                   << PixelFormatToString(desc.format);
    return nullptr;
  }
  const bool is_depth = IsDepthStencilFormat(desc.format);

  D3D12_RESOURCE_DESC resource_desc = {};
  resource_desc.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
  resource_desc.Width = static_cast<UINT64>(desc.size.width);
  resource_desc.Height = static_cast<UINT>(desc.size.height);
  switch (desc.type) {
    case TextureType::kTextureCube:
      resource_desc.DepthOrArraySize = 6;
      break;
    case TextureType::kTexture2DArray:
      resource_desc.DepthOrArraySize = desc.array_layer_count;
      break;
    case TextureType::kTexture2D:
    case TextureType::kTexture2DMultisample:
    case TextureType::kTextureExternalOES:
      resource_desc.DepthOrArraySize = 1;
      break;
  }
  resource_desc.MipLevels = static_cast<UINT16>(desc.mip_count);
  resource_desc.Format = format;
  resource_desc.SampleDesc.Count = ToD3D12SampleCount(desc.sample_count);
  resource_desc.SampleDesc.Quality = 0;
  resource_desc.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
  resource_desc.Flags = D3D12_RESOURCE_FLAG_NONE;

  if (is_depth) {
    resource_desc.Flags |= D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL;
  } else if (!IsCompressed(desc.format)) {
    // Mip generation and resizes draw into the destination, and the blit API
    // allows any sampled texture as a destination, so every color texture
    // must be renderable.
    // TODO(d3d12): measure whether this costs sampling performance on any
    // hardware and, if so, fall back to a compute copy for sample only
    // textures.
    resource_desc.Flags |= D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
  }
  if (desc.usage & TextureUsage::kShaderWrite) {
    resource_desc.Flags |= D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
  }

  D3D12_CLEAR_VALUE clear_value = {};
  clear_value.Format = format;
  const D3D12_CLEAR_VALUE* clear = nullptr;
  if (is_depth) {
    clear_value.DepthStencil.Depth = 0.0f;
    clear_value.DepthStencil.Stencil = 0;
    clear = &clear_value;
  } else if (resource_desc.Flags & D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET) {
    clear = &clear_value;
  }

  D3D12_HEAP_PROPERTIES heap = {};
  heap.Type = D3D12_HEAP_TYPE_DEFAULT;

  // TODO(d3d12): transient attachments could alias one placed allocation per
  // frame since no memoryless storage exists. They are plain default heap
  // textures for now.
  ComPtr<ID3D12Resource> resource;
  HRESULT result = device_->CreateCommittedResource(
      &heap, D3D12_HEAP_FLAG_NONE, &resource_desc, D3D12_RESOURCE_STATE_COMMON,
      clear, IID_PPV_ARGS(&resource));
  if (FAILED(result)) {
    VALIDATION_LOG << "Could not create texture " << desc.size << " "
                   << PixelFormatToString(desc.format) << ": "
                   << HResultToString(result);
    return nullptr;
  }

  const D3D12_RESOURCE_ALLOCATION_INFO info =
      device_->GetResourceAllocationInfo(0, 1, &resource_desc);
  allocated_bytes_ += info.SizeInBytes;

  return std::make_shared<TextureD3D12>(context_, desc, std::move(resource),
                                        D3D12_RESOURCE_STATE_COMMON);
}

}  // namespace impeller
