// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_WINDOWS_D3D12_PRESENTER_H_
#define FLUTTER_SHELL_PLATFORM_WINDOWS_D3D12_PRESENTER_H_

#include <windows.h>

#include <d3d12.h>
#include <dcomp.h>
#include <dxgi1_6.h>
#include <wrl/client.h>

#include <array>
#include <atomic>
#include <memory>

#include "flutter/fml/macros.h"

namespace flutter {
namespace d3d12 {

class Manager;

// Shows frames in a window through a DirectComposition swapchain. Each frame
// is copied from the texture the engine rendered into the next back buffer.
class Presenter {
 public:
  static std::unique_ptr<Presenter> Create(Manager& manager,
                                           HWND hwnd,
                                           size_t width,
                                           size_t height);

  virtual ~Presenter();

  virtual bool IsValid() const;

  // The size of the back buffers in physical pixels.
  virtual size_t width() const;
  virtual size_t height() const;

  // Copies |source|, a B8G8R8A8 texture of the presenter's size in the common
  // state, into the next back buffer and presents it. Must run on the thread
  // that renders, after the rendering was submitted to the manager's queue.
  virtual bool Present(ID3D12Resource* source);

  // Presents a transparent frame.
  virtual bool Clear();

  // Resizes the back buffers. Waits for the queue to go idle first.
  virtual bool Resize(size_t width, size_t height);

  // Whether presents wait for the vertical blank. On by default. Without it a
  // present returns at once, which only matters when the desktop compositor is
  // off.
  virtual void SetVSyncEnabled(bool enabled);
  virtual bool vsync_enabled() const;

 protected:
  // For mocks.
  Presenter();

 private:
  static constexpr UINT kBufferCount = 3u;

  Manager* manager_ = nullptr;
  HWND hwnd_ = nullptr;
  size_t width_ = 0u;
  size_t height_ = 0u;
  std::atomic<bool> vsync_enabled_ = true;
  Microsoft::WRL::ComPtr<IDXGISwapChain3> swapchain_;
  Microsoft::WRL::ComPtr<IDCompositionDesktopDevice> dcomp_device_;
  Microsoft::WRL::ComPtr<IDCompositionTarget> dcomp_target_;
  Microsoft::WRL::ComPtr<IDCompositionVisual2> dcomp_visual_;
  Microsoft::WRL::ComPtr<ID3D12DescriptorHeap> rtv_heap_;
  UINT rtv_size_ = 0u;
  std::array<Microsoft::WRL::ComPtr<ID3D12Resource>, kBufferCount>
      back_buffers_;
  std::array<Microsoft::WRL::ComPtr<ID3D12CommandAllocator>, kBufferCount>
      allocators_;
  std::array<uint64_t, kBufferCount> fence_values_ = {};
  Microsoft::WRL::ComPtr<ID3D12GraphicsCommandList> list_;
  Microsoft::WRL::ComPtr<ID3D12Fence> fence_;
  HANDLE fence_event_ = nullptr;
  uint64_t fence_value_ = 0u;
  bool is_valid_ = false;

  bool Initialize(Manager& manager, HWND hwnd, size_t width, size_t height);

  bool AcquireBackBuffers();

  void ReleaseBackBuffers();

  // Waits until the GPU is done with the command list that last used the
  // back buffer at |index|.
  bool WaitForBuffer(UINT index);

  bool WaitForAllBuffers();

  // Executes the open command list, presents, and fences |index|.
  bool SubmitAndPresent(UINT index);

  D3D12_CPU_DESCRIPTOR_HANDLE RenderTargetView(UINT index) const;

  FML_DISALLOW_COPY_AND_ASSIGN(Presenter);
};

}  // namespace d3d12
}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_WINDOWS_D3D12_PRESENTER_H_
