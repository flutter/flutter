// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/windows/d3d12/presenter.h"

#include <algorithm>

#include "flutter/fml/logging.h"
#include "flutter/shell/platform/windows/d3d12/manager.h"

namespace flutter {
namespace d3d12 {

using Microsoft::WRL::ComPtr;

namespace {

constexpr DXGI_FORMAT kBackBufferFormat = DXGI_FORMAT_B8G8R8A8_UNORM;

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

std::unique_ptr<Presenter> Presenter::Create(Manager& manager,
                                             HWND hwnd,
                                             size_t width,
                                             size_t height) {
  std::unique_ptr<Presenter> presenter(new Presenter());
  if (!presenter->Initialize(manager, hwnd, width, height)) {
    return nullptr;
  }
  return presenter;
}

Presenter::Presenter() = default;

Presenter::~Presenter() {
  if (is_valid_) {
    WaitForAllBuffers();
  }
  if (fence_event_) {
    ::CloseHandle(fence_event_);
  }
}

bool Presenter::Initialize(Manager& manager,
                           HWND hwnd,
                           size_t width,
                           size_t height) {
  manager_ = &manager;
  hwnd_ = hwnd;
  width_ = std::max<size_t>(width, 1u);
  height_ = std::max<size_t>(height, 1u);
  if (!manager.IsValid() || !hwnd) {
    return false;
  }
  ID3D12Device* device = manager.device();

  DXGI_SWAP_CHAIN_DESC1 desc = {};
  desc.Width = static_cast<UINT>(width_);
  desc.Height = static_cast<UINT>(height_);
  desc.Format = kBackBufferFormat;
  desc.SampleDesc.Count = 1u;
  desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  desc.BufferCount = kBufferCount;
  desc.Scaling = DXGI_SCALING_STRETCH;
  desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
  // Composition swapchains must say how their alpha is meant. Flutter renders
  // premultiplied color, so the window shows through where the frame is
  // transparent.
  desc.AlphaMode = DXGI_ALPHA_MODE_PREMULTIPLIED;
  ComPtr<IDXGISwapChain1> swapchain1;
  if (FAILED(manager.factory()->CreateSwapChainForComposition(
          manager.queue(), &desc, nullptr, &swapchain1))) {
    FML_LOG(ERROR) << "Could not create a composition swapchain.";
    return false;
  }
  if (FAILED(swapchain1.As(&swapchain_))) {
    return false;
  }

  if (FAILED(
          ::DCompositionCreateDevice2(nullptr, IID_PPV_ARGS(&dcomp_device_)))) {
    FML_LOG(ERROR) << "Could not create a DirectComposition device.";
    return false;
  }
  if (FAILED(dcomp_device_->CreateTargetForHwnd(hwnd, TRUE, &dcomp_target_))) {
    FML_LOG(ERROR) << "Could not bind DirectComposition to the window.";
    return false;
  }
  if (FAILED(dcomp_device_->CreateVisual(&dcomp_visual_)) ||
      FAILED(dcomp_visual_->SetContent(swapchain_.Get())) ||
      FAILED(dcomp_target_->SetRoot(dcomp_visual_.Get())) ||
      FAILED(dcomp_device_->Commit())) {
    FML_LOG(ERROR) << "Could not set up the DirectComposition visual.";
    return false;
  }

  D3D12_DESCRIPTOR_HEAP_DESC heap_desc = {};
  heap_desc.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
  heap_desc.NumDescriptors = kBufferCount;
  if (FAILED(
          device->CreateDescriptorHeap(&heap_desc, IID_PPV_ARGS(&rtv_heap_)))) {
    return false;
  }
  rtv_size_ =
      device->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_RTV);

  for (UINT i = 0u; i < kBufferCount; i++) {
    if (FAILED(device->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT,
                                              IID_PPV_ARGS(&allocators_[i])))) {
      return false;
    }
  }
  if (FAILED(device->CreateCommandList(0u, D3D12_COMMAND_LIST_TYPE_DIRECT,
                                       allocators_[0].Get(), nullptr,
                                       IID_PPV_ARGS(&list_)))) {
    return false;
  }
  list_->Close();
  if (FAILED(device->CreateFence(0u, D3D12_FENCE_FLAG_NONE,
                                 IID_PPV_ARGS(&fence_)))) {
    return false;
  }
  fence_event_ = ::CreateEventW(nullptr, FALSE, FALSE, nullptr);
  if (!fence_event_) {
    return false;
  }
  if (!AcquireBackBuffers()) {
    return false;
  }
  is_valid_ = true;
  return true;
}

bool Presenter::AcquireBackBuffers() {
  for (UINT i = 0u; i < kBufferCount; i++) {
    if (FAILED(swapchain_->GetBuffer(i, IID_PPV_ARGS(&back_buffers_[i])))) {
      FML_LOG(ERROR) << "Could not get swapchain buffer " << i << ".";
      return false;
    }
    back_buffers_[i]->SetName(L"Flutter Back Buffer");
    D3D12_RENDER_TARGET_VIEW_DESC rtv_desc = {};
    rtv_desc.Format = kBackBufferFormat;
    rtv_desc.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2D;
    manager_->device()->CreateRenderTargetView(back_buffers_[i].Get(),
                                               &rtv_desc, RenderTargetView(i));
  }
  return true;
}

void Presenter::ReleaseBackBuffers() {
  for (auto& buffer : back_buffers_) {
    buffer.Reset();
  }
}

D3D12_CPU_DESCRIPTOR_HANDLE Presenter::RenderTargetView(UINT index) const {
  D3D12_CPU_DESCRIPTOR_HANDLE handle =
      rtv_heap_->GetCPUDescriptorHandleForHeapStart();
  handle.ptr += static_cast<SIZE_T>(index) * rtv_size_;
  return handle;
}

bool Presenter::IsValid() const {
  return is_valid_;
}

size_t Presenter::width() const {
  return width_;
}

size_t Presenter::height() const {
  return height_;
}

void Presenter::SetVSyncEnabled(bool enabled) {
  vsync_enabled_ = enabled;
}

bool Presenter::vsync_enabled() const {
  return vsync_enabled_;
}

bool Presenter::WaitForBuffer(UINT index) {
  const uint64_t value = fence_values_[index];
  if (value == 0u || fence_->GetCompletedValue() >= value) {
    return true;
  }
  if (FAILED(fence_->SetEventOnCompletion(value, fence_event_))) {
    return false;
  }
  ::WaitForSingleObject(fence_event_, INFINITE);
  return true;
}

bool Presenter::WaitForAllBuffers() {
  for (UINT i = 0u; i < kBufferCount; i++) {
    if (!WaitForBuffer(i)) {
      return false;
    }
  }
  return true;
}

bool Presenter::SubmitAndPresent(UINT index) {
  if (FAILED(list_->Close())) {
    return false;
  }
  ID3D12CommandList* lists[] = {list_.Get()};
  manager_->queue()->ExecuteCommandLists(1u, lists);
  const HRESULT result = swapchain_->Present(vsync_enabled_ ? 1u : 0u, 0u);
  if (FAILED(result)) {
    FML_LOG(ERROR) << "Present failed with 0x" << std::hex << result << ".";
    if (result == DXGI_ERROR_DEVICE_REMOVED ||
        result == DXGI_ERROR_DEVICE_RESET) {
      // TODO(d3d12): recreate the device and the view's presenter, or fall
      // back to ANGLE, instead of failing every later frame.
      FML_LOG(ERROR) << "The Direct3D 12 device was removed: 0x" << std::hex
                     << manager_->device()->GetDeviceRemovedReason() << ".";
      is_valid_ = false;
    }
    return false;
  }
  fence_values_[index] = ++fence_value_;
  return SUCCEEDED(manager_->queue()->Signal(fence_.Get(), fence_value_));
}

bool Presenter::Present(ID3D12Resource* source) {
  if (!is_valid_ || !source) {
    return false;
  }
  const D3D12_RESOURCE_DESC source_desc = source->GetDesc();
  if (source_desc.Width != static_cast<UINT64>(width_) ||
      source_desc.Height != static_cast<UINT>(height_) ||
      source_desc.Format != kBackBufferFormat) {
    FML_LOG(ERROR) << "The frame does not match the presenter's buffers.";
    return false;
  }
  const UINT index = swapchain_->GetCurrentBackBufferIndex();
  if (!WaitForBuffer(index)) {
    return false;
  }
  if (FAILED(allocators_[index]->Reset()) ||
      FAILED(list_->Reset(allocators_[index].Get(), nullptr))) {
    return false;
  }
  ID3D12Resource* back_buffer = back_buffers_[index].Get();
  D3D12_RESOURCE_BARRIER before[] = {
      Transition(back_buffer, D3D12_RESOURCE_STATE_PRESENT,
                 D3D12_RESOURCE_STATE_COPY_DEST),
      Transition(source, D3D12_RESOURCE_STATE_COMMON,
                 D3D12_RESOURCE_STATE_COPY_SOURCE),
  };
  list_->ResourceBarrier(2u, before);
  list_->CopyResource(back_buffer, source);
  D3D12_RESOURCE_BARRIER after[] = {
      Transition(back_buffer, D3D12_RESOURCE_STATE_COPY_DEST,
                 D3D12_RESOURCE_STATE_PRESENT),
      Transition(source, D3D12_RESOURCE_STATE_COPY_SOURCE,
                 D3D12_RESOURCE_STATE_COMMON),
  };
  list_->ResourceBarrier(2u, after);
  return SubmitAndPresent(index);
}

bool Presenter::Clear() {
  if (!is_valid_) {
    return false;
  }
  const UINT index = swapchain_->GetCurrentBackBufferIndex();
  if (!WaitForBuffer(index)) {
    return false;
  }
  if (FAILED(allocators_[index]->Reset()) ||
      FAILED(list_->Reset(allocators_[index].Get(), nullptr))) {
    return false;
  }
  ID3D12Resource* back_buffer = back_buffers_[index].Get();
  auto to_target = Transition(back_buffer, D3D12_RESOURCE_STATE_PRESENT,
                              D3D12_RESOURCE_STATE_RENDER_TARGET);
  list_->ResourceBarrier(1u, &to_target);
  const float transparent[4] = {0.0f, 0.0f, 0.0f, 0.0f};
  list_->ClearRenderTargetView(RenderTargetView(index), transparent, 0u,
                               nullptr);
  auto to_present = Transition(back_buffer, D3D12_RESOURCE_STATE_RENDER_TARGET,
                               D3D12_RESOURCE_STATE_PRESENT);
  list_->ResourceBarrier(1u, &to_present);
  return SubmitAndPresent(index);
}

bool Presenter::Resize(size_t width, size_t height) {
  if (!is_valid_) {
    return false;
  }
  width = std::max<size_t>(width, 1u);
  height = std::max<size_t>(height, 1u);
  if (width == width_ && height == height_) {
    return true;
  }
  // Every reference to the old buffers has to be gone, including the ones in
  // command lists the engine submitted.
  if (!manager_->WaitIdle() || !WaitForAllBuffers()) {
    return false;
  }
  ReleaseBackBuffers();
  if (FAILED(swapchain_->ResizeBuffers(kBufferCount, static_cast<UINT>(width),
                                       static_cast<UINT>(height),
                                       kBackBufferFormat, 0u))) {
    FML_LOG(ERROR) << "Could not resize the swapchain.";
    is_valid_ = false;
    return false;
  }
  width_ = width;
  height_ = height;
  if (!AcquireBackBuffers()) {
    is_valid_ = false;
    return false;
  }
  return true;
}

}  // namespace d3d12
}  // namespace flutter
