// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/windows/d3d12/manager.h"

#include <cstring>

#include "flutter/fml/logging.h"
#include "flutter/shell/platform/windows/d3d12/presenter.h"

namespace flutter {
namespace d3d12 {

using Microsoft::WRL::ComPtr;

namespace {

constexpr D3D_FEATURE_LEVEL kMinimumFeatureLevel = D3D_FEATURE_LEVEL_11_0;

bool SupportsD3D12(IDXGIAdapter1* adapter) {
  return SUCCEEDED(::D3D12CreateDevice(adapter, kMinimumFeatureLevel,
                                       __uuidof(ID3D12Device), nullptr));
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

}  // namespace

std::unique_ptr<Manager> Manager::Create(GpuPreference gpu_preference,
                                         bool use_warp,
                                         bool enable_debug_layer) {
  std::unique_ptr<Manager> manager(new Manager());
  if (!manager->Initialize(gpu_preference, use_warp, enable_debug_layer)) {
    return nullptr;
  }
  return manager;
}

Manager::Manager() = default;

Manager::~Manager() {
  if (is_valid_) {
    WaitIdle();
  }
  if (fence_event_) {
    ::CloseHandle(fence_event_);
  }
}

bool Manager::Initialize(GpuPreference gpu_preference,
                         bool use_warp,
                         bool enable_debug_layer) {
  UINT factory_flags = 0u;
  if (enable_debug_layer) {
    ComPtr<ID3D12Debug> debug;
    if (SUCCEEDED(::D3D12GetDebugInterface(IID_PPV_ARGS(&debug)))) {
      debug->EnableDebugLayer();
      factory_flags |= DXGI_CREATE_FACTORY_DEBUG;
    } else {
      FML_LOG(WARNING) << "The Direct3D 12 debug layer is not installed.";
    }
  }
  if (FAILED(::CreateDXGIFactory2(factory_flags, IID_PPV_ARGS(&factory_)))) {
    FML_LOG(ERROR) << "Could not create a DXGI factory.";
    return false;
  }
  if (!PickAdapter(gpu_preference, use_warp)) {
    FML_LOG(ERROR) << "No adapter supports Direct3D 12.";
    return false;
  }
  if (FAILED(::D3D12CreateDevice(adapter_.Get(), kMinimumFeatureLevel,
                                 IID_PPV_ARGS(&device_)))) {
    FML_LOG(ERROR) << "Could not create a Direct3D 12 device.";
    return false;
  }
  D3D12_COMMAND_QUEUE_DESC queue_desc = {};
  queue_desc.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
  if (FAILED(device_->CreateCommandQueue(&queue_desc, IID_PPV_ARGS(&queue_)))) {
    FML_LOG(ERROR) << "Could not create a Direct3D 12 command queue.";
    return false;
  }
  queue_->SetName(L"Flutter Direct Queue");
  if (FAILED(device_->CreateFence(0u, D3D12_FENCE_FLAG_NONE,
                                  IID_PPV_ARGS(&fence_)))) {
    return false;
  }
  fence_event_ = ::CreateEventW(nullptr, FALSE, FALSE, nullptr);
  if (!fence_event_) {
    return false;
  }
  if (FAILED(device_->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT,
                                             IID_PPV_ARGS(&allocator_))) ||
      FAILED(device_->CreateCommandList(0u, D3D12_COMMAND_LIST_TYPE_DIRECT,
                                        allocator_.Get(), nullptr,
                                        IID_PPV_ARGS(&list_)))) {
    return false;
  }
  // Lists are created open. ExecuteAndWait resets them before recording.
  list_->Close();
  is_valid_ = true;
  return true;
}

bool Manager::PickAdapter(GpuPreference gpu_preference, bool use_warp) {
  if (use_warp) {
    ComPtr<IDXGIAdapter> warp;
    if (FAILED(factory_->EnumWarpAdapter(IID_PPV_ARGS(&warp))) ||
        FAILED(warp.As(&adapter_))) {
      return false;
    }
    is_warp_ = true;
    return SupportsD3D12(adapter_.Get());
  }

  ComPtr<IDXGIFactory6> factory6;
  if (gpu_preference != GpuPreference::NoPreference &&
      SUCCEEDED(factory_.As(&factory6))) {
    const DXGI_GPU_PREFERENCE preference =
        gpu_preference == GpuPreference::LowPowerPreference
            ? DXGI_GPU_PREFERENCE_MINIMUM_POWER
            : DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE;
    for (UINT i = 0u;; i++) {
      ComPtr<IDXGIAdapter1> adapter;
      if (FAILED(factory6->EnumAdapterByGpuPreference(
              i, preference, IID_PPV_ARGS(&adapter)))) {
        break;
      }
      DXGI_ADAPTER_DESC1 desc = {};
      adapter->GetDesc1(&desc);
      if (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) {
        continue;
      }
      if (SupportsD3D12(adapter.Get())) {
        adapter_ = adapter;
        return true;
      }
    }
  }

  for (UINT i = 0u;; i++) {
    ComPtr<IDXGIAdapter1> adapter;
    if (FAILED(factory_->EnumAdapters1(i, &adapter))) {
      break;
    }
    DXGI_ADAPTER_DESC1 desc = {};
    adapter->GetDesc1(&desc);
    if (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) {
      continue;
    }
    if (SupportsD3D12(adapter.Get())) {
      adapter_ = adapter;
      return true;
    }
  }
  return false;
}

bool Manager::IsValid() const {
  return is_valid_;
}

ID3D12Device* Manager::device() const {
  return device_.Get();
}

ID3D12CommandQueue* Manager::queue() const {
  return queue_.Get();
}

IDXGIFactory4* Manager::factory() const {
  return factory_.Get();
}

bool Manager::is_warp() const {
  return is_warp_;
}

bool Manager::GetAdapter(IDXGIAdapter** adapter_out) const {
  if (!adapter_ || !adapter_out) {
    return false;
  }
  return SUCCEEDED(adapter_.CopyTo(adapter_out));
}

std::unique_ptr<Presenter> Manager::CreatePresenter(HWND hwnd,
                                                    size_t width,
                                                    size_t height) {
  return Presenter::Create(*this, hwnd, width, height);
}

ComPtr<ID3D12Resource> Manager::CreateTexture(size_t width,
                                              size_t height,
                                              DXGI_FORMAT format,
                                              bool render_target) const {
  if (!is_valid_ || width == 0u || height == 0u) {
    return nullptr;
  }
  D3D12_HEAP_PROPERTIES heap = {};
  heap.Type = D3D12_HEAP_TYPE_DEFAULT;
  D3D12_RESOURCE_DESC desc = {};
  desc.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
  desc.Width = static_cast<UINT64>(width);
  desc.Height = static_cast<UINT>(height);
  desc.DepthOrArraySize = 1u;
  desc.MipLevels = 1u;
  desc.Format = format;
  desc.SampleDesc.Count = 1u;
  desc.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
  // Textures handed to the engine for sampling come back in the common state
  // on their own thanks to simultaneous access, so the next frame's copy can
  // assume it. Render targets cannot have the flag with multisampling and are
  // returned to the common state by the engine explicitly.
  desc.Flags = render_target ? D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET
                             : D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS;
  ComPtr<ID3D12Resource> texture;
  if (FAILED(device_->CreateCommittedResource(
          &heap, D3D12_HEAP_FLAG_NONE, &desc, D3D12_RESOURCE_STATE_COMMON,
          nullptr, IID_PPV_ARGS(&texture)))) {
    FML_LOG(ERROR) << "Could not create a " << width << "x" << height
                   << " Direct3D 12 texture.";
    return nullptr;
  }
  return texture;
}

bool Manager::UploadPixels(ID3D12Resource* texture,
                           const void* pixels,
                           size_t row_bytes,
                           size_t width,
                           size_t height) {
  if (!is_valid_ || !texture || !pixels) {
    return false;
  }
  const D3D12_RESOURCE_DESC desc = texture->GetDesc();
  if (desc.Width != static_cast<UINT64>(width) ||
      desc.Height != static_cast<UINT>(height)) {
    return false;
  }
  D3D12_PLACED_SUBRESOURCE_FOOTPRINT footprint = {};
  UINT rows = 0u;
  UINT64 row_size = 0u;
  UINT64 total = 0u;
  device_->GetCopyableFootprints(&desc, 0u, 1u, 0u, &footprint, &rows,
                                 &row_size, &total);
  if (row_size > row_bytes) {
    return false;
  }

  D3D12_HEAP_PROPERTIES heap = {};
  heap.Type = D3D12_HEAP_TYPE_UPLOAD;
  D3D12_RESOURCE_DESC buffer_desc = {};
  buffer_desc.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
  buffer_desc.Width = total;
  buffer_desc.Height = 1u;
  buffer_desc.DepthOrArraySize = 1u;
  buffer_desc.MipLevels = 1u;
  buffer_desc.SampleDesc.Count = 1u;
  buffer_desc.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  ComPtr<ID3D12Resource> staging;
  if (FAILED(device_->CreateCommittedResource(
          &heap, D3D12_HEAP_FLAG_NONE, &buffer_desc,
          D3D12_RESOURCE_STATE_GENERIC_READ, nullptr,
          IID_PPV_ARGS(&staging)))) {
    FML_LOG(ERROR) << "Could not create an upload buffer.";
    return false;
  }
  uint8_t* mapped = nullptr;
  if (FAILED(staging->Map(0u, nullptr, reinterpret_cast<void**>(&mapped)))) {
    return false;
  }
  const auto* source = static_cast<const uint8_t*>(pixels);
  for (UINT row = 0u; row < rows; row++) {
    std::memcpy(mapped + footprint.Offset + row * footprint.Footprint.RowPitch,
                source + row * row_bytes, row_size);
  }
  staging->Unmap(0u, nullptr);

  // TODO(d3d12): this waits for the copy every frame. Ring the staging
  // buffers and track them with the fence instead.
  return ExecuteAndWait([&](ID3D12GraphicsCommandList* list) {
    auto to_copy = Transition(texture, D3D12_RESOURCE_STATE_COMMON,
                              D3D12_RESOURCE_STATE_COPY_DEST);
    list->ResourceBarrier(1u, &to_copy);
    D3D12_TEXTURE_COPY_LOCATION dst = {};
    dst.pResource = texture;
    dst.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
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

bool Manager::ExecuteAndWait(
    const std::function<void(ID3D12GraphicsCommandList*)>& record) {
  if (!is_valid_) {
    return false;
  }
  std::scoped_lock lock(mutex_);
  if (FAILED(allocator_->Reset()) ||
      FAILED(list_->Reset(allocator_.Get(), nullptr))) {
    return false;
  }
  record(list_.Get());
  if (FAILED(list_->Close())) {
    return false;
  }
  ID3D12CommandList* lists[] = {list_.Get()};
  queue_->ExecuteCommandLists(1u, lists);
  const uint64_t value = ++fence_value_;
  if (FAILED(queue_->Signal(fence_.Get(), value))) {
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

bool Manager::WaitIdle() {
  if (!is_valid_) {
    return false;
  }
  std::scoped_lock lock(mutex_);
  const uint64_t value = ++fence_value_;
  if (FAILED(queue_->Signal(fence_.Get(), value))) {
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

bool Manager::GetD3D11On12(ID3D11Device** device,
                           ID3D11DeviceContext** context,
                           ID3D11On12Device** on12) {
  if (!is_valid_) {
    return false;
  }
  std::scoped_lock lock(mutex_);
  if (!d3d11_device_) {
    IUnknown* queues[] = {queue_.Get()};
    ComPtr<ID3D11Device> d3d11_device;
    ComPtr<ID3D11DeviceContext> d3d11_context;
    if (FAILED(::D3D11On12CreateDevice(
            device_.Get(), D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0u,
            queues, 1u, 0u, &d3d11_device, &d3d11_context, nullptr))) {
      FML_LOG(ERROR) << "Could not create a Direct3D 11 on 12 device.";
      return false;
    }
    ComPtr<ID3D11On12Device> d3d11on12;
    if (FAILED(d3d11_device.As(&d3d11on12))) {
      return false;
    }
    d3d11_device_ = std::move(d3d11_device);
    d3d11_context_ = std::move(d3d11_context);
    d3d11on12_ = std::move(d3d11on12);
  }
  if (device) {
    d3d11_device_.CopyTo(device);
  }
  if (context) {
    d3d11_context_.CopyTo(context);
  }
  if (on12) {
    d3d11on12_.CopyTo(on12);
  }
  return true;
}

}  // namespace d3d12
}  // namespace flutter
