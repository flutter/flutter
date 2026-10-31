// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/testing/test_d3d12_context.h"

#include <cstring>
#include <vector>

#include "flutter/fml/logging.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "third_party/skia/include/core/SkColorType.h"
#include "third_party/skia/include/core/SkImageInfo.h"

namespace flutter::testing {

using Microsoft::WRL::ComPtr;

namespace {

SkColorType ToSkColorType(DXGI_FORMAT format) {
  switch (format) {
    case DXGI_FORMAT_B8G8R8A8_UNORM:
    case DXGI_FORMAT_B8G8R8A8_UNORM_SRGB:
      return kBGRA_8888_SkColorType;
    case DXGI_FORMAT_R8G8B8A8_UNORM:
    case DXGI_FORMAT_R8G8B8A8_UNORM_SRGB:
      return kRGBA_8888_SkColorType;
    default:
      return kUnknown_SkColorType;
  }
}

D3D12_RESOURCE_BARRIER Transition(ID3D12Resource* resource,
                                  D3D12_RESOURCE_STATES before,
                                  D3D12_RESOURCE_STATES after) {
  D3D12_RESOURCE_BARRIER barrier = {};
  barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
  barrier.Transition.pResource = resource;
  barrier.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
  barrier.Transition.StateBefore = before;
  barrier.Transition.StateAfter = after;
  return barrier;
}

ComPtr<ID3D12Resource> CreateBuffer(ID3D12Device* device,
                                    D3D12_HEAP_TYPE heap_type,
                                    uint64_t size,
                                    D3D12_RESOURCE_STATES state) {
  D3D12_HEAP_PROPERTIES heap = {};
  heap.Type = heap_type;
  D3D12_RESOURCE_DESC desc = {};
  desc.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
  desc.Width = size;
  desc.Height = 1u;
  desc.DepthOrArraySize = 1u;
  desc.MipLevels = 1u;
  desc.Format = DXGI_FORMAT_UNKNOWN;
  desc.SampleDesc.Count = 1u;
  desc.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  ComPtr<ID3D12Resource> buffer;
  if (FAILED(device->CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &desc,
                                             state, nullptr,
                                             IID_PPV_ARGS(&buffer)))) {
    FML_LOG(ERROR) << "Could not create a staging buffer.";
    return nullptr;
  }
  return buffer;
}

}  // namespace

TestD3D12Context::TestD3D12Context() {
  ComPtr<IDXGIFactory4> factory;
  if (FAILED(::CreateDXGIFactory2(0u, IID_PPV_ARGS(&factory)))) {
    FML_LOG(ERROR) << "Could not create a DXGI factory.";
    return;
  }
  // The software adapter renders the same everywhere, so the tests do too.
  ComPtr<IDXGIAdapter> adapter;
  if (FAILED(factory->EnumWarpAdapter(IID_PPV_ARGS(&adapter)))) {
    FML_LOG(ERROR) << "Could not find the software adapter.";
    return;
  }
  if (FAILED(::D3D12CreateDevice(adapter.Get(), D3D_FEATURE_LEVEL_11_0,
                                 IID_PPV_ARGS(&device_)))) {
    FML_LOG(ERROR) << "Could not create a Direct3D 12 device.";
    return;
  }
  D3D12_COMMAND_QUEUE_DESC queue_desc = {};
  queue_desc.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
  if (FAILED(device_->CreateCommandQueue(&queue_desc, IID_PPV_ARGS(&queue_)))) {
    FML_LOG(ERROR) << "Could not create a command queue.";
    return;
  }
  if (FAILED(device_->CreateFence(0u, D3D12_FENCE_FLAG_NONE,
                                  IID_PPV_ARGS(&fence_)))) {
    FML_LOG(ERROR) << "Could not create a fence.";
    return;
  }
  fence_event_ = ::CreateEventW(nullptr, FALSE, FALSE, nullptr);
  if (!fence_event_) {
    FML_LOG(ERROR) << "Could not create a fence event.";
    return;
  }
  if (FAILED(device_->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT,
                                             IID_PPV_ARGS(&allocator_)))) {
    FML_LOG(ERROR) << "Could not create a command allocator.";
    return;
  }
  if (FAILED(device_->CreateCommandList(0u, D3D12_COMMAND_LIST_TYPE_DIRECT,
                                        allocator_.Get(), nullptr,
                                        IID_PPV_ARGS(&list_)))) {
    FML_LOG(ERROR) << "Could not create a command list.";
    return;
  }
  // Lists are created open. Execute resets them before recording.
  list_->Close();
  is_valid_ = true;
}

TestD3D12Context::~TestD3D12Context() {
  if (is_valid_) {
    // Nothing the engine submitted may outlive the device.
    Execute([](ID3D12GraphicsCommandList*) {});
  }
  if (fence_event_) {
    ::CloseHandle(fence_event_);
  }
}

bool TestD3D12Context::IsValid() const {
  return is_valid_;
}

ID3D12Device* TestD3D12Context::GetDevice() const {
  return device_.Get();
}

ID3D12CommandQueue* TestD3D12Context::GetCommandQueue() const {
  return queue_.Get();
}

ComPtr<ID3D12Resource> TestD3D12Context::CreateTexture(
    const DlISize& size,
    DXGI_FORMAT format,
    bool render_target) const {
  if (!is_valid_ || size.IsEmpty()) {
    return nullptr;
  }
  D3D12_HEAP_PROPERTIES heap = {};
  heap.Type = D3D12_HEAP_TYPE_DEFAULT;
  D3D12_RESOURCE_DESC desc = {};
  desc.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
  desc.Width = static_cast<UINT64>(size.width);
  desc.Height = static_cast<UINT>(size.height);
  desc.DepthOrArraySize = 1u;
  desc.MipLevels = 1u;
  desc.Format = format;
  desc.SampleDesc.Count = 1u;
  desc.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
  desc.Flags = render_target ? D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET
                             : D3D12_RESOURCE_FLAG_NONE;
  ComPtr<ID3D12Resource> texture;
  if (FAILED(device_->CreateCommittedResource(
          &heap, D3D12_HEAP_FLAG_NONE, &desc, D3D12_RESOURCE_STATE_COMMON,
          nullptr, IID_PPV_ARGS(&texture)))) {
    FML_LOG(ERROR) << "Could not create a " << size.width << "x" << size.height
                   << " texture.";
    return nullptr;
  }
  return texture;
}

bool TestD3D12Context::Execute(
    const std::function<void(ID3D12GraphicsCommandList*)>& record) {
  std::scoped_lock lock(mutex_);
  if (FAILED(allocator_->Reset()) ||
      FAILED(list_->Reset(allocator_.Get(), nullptr))) {
    FML_LOG(ERROR) << "Could not reset the command list.";
    return false;
  }
  record(list_.Get());
  if (FAILED(list_->Close())) {
    FML_LOG(ERROR) << "Could not close the command list.";
    return false;
  }
  ID3D12CommandList* lists[] = {list_.Get()};
  queue_->ExecuteCommandLists(1u, lists);
  const uint64_t value = ++fence_value_;
  if (FAILED(queue_->Signal(fence_.Get(), value))) {
    FML_LOG(ERROR) << "Could not signal the fence.";
    return false;
  }
  if (fence_->GetCompletedValue() < value) {
    if (FAILED(fence_->SetEventOnCompletion(value, fence_event_))) {
      return false;
    }
    ::WaitForSingleObject(fence_event_, INFINITE);
  }
  return true;
}

bool TestD3D12Context::UploadPixels(ID3D12Resource* texture,
                                    const SkPixmap& pixmap) {
  if (!is_valid_ || !texture || pixmap.info().bytesPerPixel() != 4) {
    return false;
  }
  const D3D12_RESOURCE_DESC desc = texture->GetDesc();
  if (desc.Width != static_cast<UINT64>(pixmap.width()) ||
      desc.Height != static_cast<UINT>(pixmap.height())) {
    FML_LOG(ERROR) << "Pixel data does not match the texture size.";
    return false;
  }
  D3D12_PLACED_SUBRESOURCE_FOOTPRINT footprint = {};
  UINT rows = 0u;
  UINT64 row_size = 0u;
  UINT64 total = 0u;
  device_->GetCopyableFootprints(&desc, 0u, 1u, 0u, &footprint, &rows,
                                 &row_size, &total);
  auto staging = CreateBuffer(device_.Get(), D3D12_HEAP_TYPE_UPLOAD, total,
                              D3D12_RESOURCE_STATE_GENERIC_READ);
  if (!staging) {
    return false;
  }
  uint8_t* mapped = nullptr;
  if (FAILED(staging->Map(0u, nullptr, reinterpret_cast<void**>(&mapped)))) {
    return false;
  }
  for (UINT row = 0u; row < rows; row++) {
    std::memcpy(mapped + footprint.Offset + row * footprint.Footprint.RowPitch,
                pixmap.addr(0, row), row_size);
  }
  staging->Unmap(0u, nullptr);

  return Execute([&](ID3D12GraphicsCommandList* list) {
    auto to_copy = Transition(texture, D3D12_RESOURCE_STATE_COMMON,
                              D3D12_RESOURCE_STATE_COPY_DEST);
    list->ResourceBarrier(1u, &to_copy);
    D3D12_TEXTURE_COPY_LOCATION dst = {};
    dst.pResource = texture;
    dst.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
    dst.SubresourceIndex = 0u;
    D3D12_TEXTURE_COPY_LOCATION src = {};
    src.pResource = staging.Get();
    src.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
    src.PlacedFootprint = footprint;
    list->CopyTextureRegion(&dst, 0u, 0u, 0u, &src, nullptr);
    auto to_common = Transition(texture, D3D12_RESOURCE_STATE_COPY_DEST,
                                D3D12_RESOURCE_STATE_COMMON);
    list->ResourceBarrier(1u, &to_common);
  });
}

sk_sp<SkImage> TestD3D12Context::ReadbackTexture(ID3D12Resource* texture) {
  if (!is_valid_ || !texture) {
    return nullptr;
  }
  const D3D12_RESOURCE_DESC desc = texture->GetDesc();
  const SkColorType color_type = ToSkColorType(desc.Format);
  if (color_type == kUnknown_SkColorType) {
    FML_LOG(ERROR) << "Cannot read back texture format " << desc.Format;
    return nullptr;
  }
  D3D12_PLACED_SUBRESOURCE_FOOTPRINT footprint = {};
  UINT rows = 0u;
  UINT64 row_size = 0u;
  UINT64 total = 0u;
  device_->GetCopyableFootprints(&desc, 0u, 1u, 0u, &footprint, &rows,
                                 &row_size, &total);
  auto staging = CreateBuffer(device_.Get(), D3D12_HEAP_TYPE_READBACK, total,
                              D3D12_RESOURCE_STATE_COPY_DEST);
  if (!staging) {
    return nullptr;
  }
  const bool copied = Execute([&](ID3D12GraphicsCommandList* list) {
    auto to_copy = Transition(texture, D3D12_RESOURCE_STATE_COMMON,
                              D3D12_RESOURCE_STATE_COPY_SOURCE);
    list->ResourceBarrier(1u, &to_copy);
    D3D12_TEXTURE_COPY_LOCATION dst = {};
    dst.pResource = staging.Get();
    dst.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
    dst.PlacedFootprint = footprint;
    D3D12_TEXTURE_COPY_LOCATION src = {};
    src.pResource = texture;
    src.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
    src.SubresourceIndex = 0u;
    list->CopyTextureRegion(&dst, 0u, 0u, 0u, &src, nullptr);
    auto to_common = Transition(texture, D3D12_RESOURCE_STATE_COPY_SOURCE,
                                D3D12_RESOURCE_STATE_COMMON);
    list->ResourceBarrier(1u, &to_common);
  });
  if (!copied) {
    return nullptr;
  }

  const SkImageInfo info = SkImageInfo::Make(static_cast<int>(desc.Width),
                                             static_cast<int>(desc.Height),
                                             color_type, kPremul_SkAlphaType);
  SkBitmap bitmap;
  if (!bitmap.tryAllocPixels(info)) {
    return nullptr;
  }
  const uint8_t* mapped = nullptr;
  const D3D12_RANGE read_range = {0u, static_cast<SIZE_T>(total)};
  if (FAILED(staging->Map(
          0u, &read_range,
          reinterpret_cast<void**>(const_cast<uint8_t**>(&mapped))))) {
    return nullptr;
  }
  for (UINT row = 0u; row < rows; row++) {
    std::memcpy(bitmap.getAddr(0, static_cast<int>(row)),
                mapped + footprint.Offset + row * footprint.Footprint.RowPitch,
                row_size);
  }
  const D3D12_RANGE no_write = {0u, 0u};
  staging->Unmap(0u, &no_write);
  bitmap.setImmutable();
  return SkImages::RasterFromBitmap(bitmap);
}

}  // namespace flutter::testing
