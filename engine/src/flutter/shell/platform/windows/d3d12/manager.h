// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_WINDOWS_D3D12_MANAGER_H_
#define FLUTTER_SHELL_PLATFORM_WINDOWS_D3D12_MANAGER_H_

#include <windows.h>

#include <d3d11on12.h>
#include <d3d12.h>
#include <dxgi1_6.h>
#include <wrl/client.h>

#include <functional>
#include <memory>
#include <mutex>

#include "flutter/fml/macros.h"

namespace flutter {
namespace d3d12 {

enum class GpuPreference {
  NoPreference,
  LowPowerPreference,
  HighPerformancePreference,
};

class Presenter;

// Owns the Direct3D 12 device and the direct queue the engine renders on, and
// does the shell's own GPU work on them: presenting, uploading pixel buffers,
// and copying textures plugins share.
class Manager {
 public:
  // Creates a manager, or null when no adapter supports Direct3D 12.
  //
  // |use_warp| renders on the software adapter. |enable_debug_layer| turns on
  // the Direct3D 12 debug layer before the device is created.
  static std::unique_ptr<Manager> Create(GpuPreference gpu_preference,
                                         bool use_warp,
                                         bool enable_debug_layer);

  virtual ~Manager();

  bool IsValid() const;

  ID3D12Device* device() const;

  ID3D12CommandQueue* queue() const;

  IDXGIFactory4* factory() const;

  bool is_warp() const;

  // The adapter the device was created on.
  bool GetAdapter(IDXGIAdapter** adapter_out) const;

  // Creates a presenter that shows frames in a window.
  virtual std::unique_ptr<Presenter> CreatePresenter(HWND hwnd,
                                                     size_t width,
                                                     size_t height);

  // Creates a 2D texture in the common state. A render target texture can be
  // rendered to; any other texture allows simultaneous access, so it returns
  // to the common state whenever the GPU finishes with it.
  Microsoft::WRL::ComPtr<ID3D12Resource> CreateTexture(
      size_t width,
      size_t height,
      DXGI_FORMAT format,
      bool render_target) const;

  // Copies 32 bit pixels into a texture and waits for the copy.
  bool UploadPixels(ID3D12Resource* texture,
                    const void* pixels,
                    size_t row_bytes,
                    size_t width,
                    size_t height);

  // Records |record| into a command list, executes it on the queue and waits
  // for it to complete.
  bool ExecuteAndWait(
      const std::function<void(ID3D12GraphicsCommandList*)>& record);

  // Waits for everything submitted to the queue so far, by anyone.
  bool WaitIdle();

  // A Direct3D 11 device layered on this device and queue, created on first
  // use. It opens the shared textures plugins hand over and copies them into
  // textures the engine can sample.
  bool GetD3D11On12(ID3D11Device** device,
                    ID3D11DeviceContext** context,
                    ID3D11On12Device** on12);

 protected:
  // For mocks.
  Manager();

 private:
  bool Initialize(GpuPreference gpu_preference,
                  bool use_warp,
                  bool enable_debug_layer);

  bool PickAdapter(GpuPreference gpu_preference, bool use_warp);

  Microsoft::WRL::ComPtr<IDXGIFactory4> factory_;
  Microsoft::WRL::ComPtr<IDXGIAdapter1> adapter_;
  Microsoft::WRL::ComPtr<ID3D12Device> device_;
  Microsoft::WRL::ComPtr<ID3D12CommandQueue> queue_;
  Microsoft::WRL::ComPtr<ID3D12Fence> fence_;
  HANDLE fence_event_ = nullptr;
  uint64_t fence_value_ = 0u;
  Microsoft::WRL::ComPtr<ID3D12CommandAllocator> allocator_;
  Microsoft::WRL::ComPtr<ID3D12GraphicsCommandList> list_;
  Microsoft::WRL::ComPtr<ID3D11Device> d3d11_device_;
  Microsoft::WRL::ComPtr<ID3D11DeviceContext> d3d11_context_;
  Microsoft::WRL::ComPtr<ID3D11On12Device> d3d11on12_;
  std::mutex mutex_;
  bool is_warp_ = false;
  bool is_valid_ = false;

  FML_DISALLOW_COPY_AND_ASSIGN(Manager);
};

}  // namespace d3d12
}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_WINDOWS_D3D12_MANAGER_H_
