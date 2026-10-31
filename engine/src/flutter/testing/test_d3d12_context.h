// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_TESTING_TEST_D3D12_CONTEXT_H_
#define FLUTTER_TESTING_TEST_D3D12_CONTEXT_H_

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif

#include <windows.h>

#include <d3d12.h>
#include <dxgi1_6.h>
#include <wrl/client.h>

#include <functional>
#include <mutex>

#include "flutter/display_list/geometry/dl_geometry_types.h"
#include "flutter/fml/macros.h"
#include "flutter/fml/memory/ref_counted.h"
#include "third_party/skia/include/core/SkImage.h"
#include "third_party/skia/include/core/SkPixmap.h"

namespace flutter::testing {

/// A Direct3D 12 device on the software adapter, with a direct queue the
/// engine can share and helpers to move pixels in and out of textures.
class TestD3D12Context : public fml::RefCountedThreadSafe<TestD3D12Context> {
 public:
  TestD3D12Context();

  ~TestD3D12Context();

  bool IsValid() const;

  ID3D12Device* GetDevice() const;

  ID3D12CommandQueue* GetCommandQueue() const;

  /// A 2D texture in the common state, renderable when `render_target` is
  /// set.
  Microsoft::WRL::ComPtr<ID3D12Resource> CreateTexture(
      const DlISize& size,
      DXGI_FORMAT format = DXGI_FORMAT_B8G8R8A8_UNORM,
      bool render_target = true) const;

  /// Copies 32 bit pixels into a texture in the common state and waits for
  /// the copy.
  bool UploadPixels(ID3D12Resource* texture, const SkPixmap& pixmap);

  /// Waits for everything submitted to the queue, then copies a texture in
  /// the common state into a raster image.
  sk_sp<SkImage> ReadbackTexture(ID3D12Resource* texture);

 private:
  Microsoft::WRL::ComPtr<ID3D12Device> device_;
  Microsoft::WRL::ComPtr<ID3D12CommandQueue> queue_;
  Microsoft::WRL::ComPtr<ID3D12Fence> fence_;
  HANDLE fence_event_ = nullptr;
  uint64_t fence_value_ = 0u;
  Microsoft::WRL::ComPtr<ID3D12CommandAllocator> allocator_;
  Microsoft::WRL::ComPtr<ID3D12GraphicsCommandList> list_;
  std::mutex mutex_;
  bool is_valid_ = false;

  /// Records `record` into the command list, executes it, and waits for it.
  bool Execute(const std::function<void(ID3D12GraphicsCommandList*)>& record);

  FML_FRIEND_MAKE_REF_COUNTED(TestD3D12Context);
  FML_FRIEND_REF_COUNTED_THREAD_SAFE(TestD3D12Context);
  FML_DISALLOW_COPY_AND_ASSIGN(TestD3D12Context);
};

}  // namespace flutter::testing

#endif  // FLUTTER_TESTING_TEST_D3D12_CONTEXT_H_
