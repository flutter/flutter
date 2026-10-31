// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_TRACKED_OBJECTS_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_TRACKED_OBJECTS_D3D12_H_

#include <memory>
#include <vector>

#include "impeller/core/device_buffer.h"
#include "impeller/core/texture.h"
#include "impeller/renderer/backend/d3d12/command_pool_d3d12.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"

namespace impeller {

/// Everything a command list references, kept alive until the GPU has run it.
/// The fence waiter drops the whole set at completion, which also returns the
/// list and allocator to their pool.
class TrackedObjectsD3D12 {
 public:
  TrackedObjectsD3D12(std::shared_ptr<CommandPoolD3D12> pool,
                      CommandListEntryD3D12 entry);

  ~TrackedObjectsD3D12();

  bool IsValid() const;

  ID3D12GraphicsCommandList* GetCommandList() const;

  void Track(std::shared_ptr<const DeviceBuffer> buffer);

  void Track(std::shared_ptr<const Texture> texture);

  void Track(ComPtr<IUnknown> object);

  /// Called once the list has been submitted. Buffers decay to the common
  /// state when the batch finishes, so their tracking restarts from there.
  void MarkBuffersDecayed() const;

 private:
  std::shared_ptr<CommandPoolD3D12> pool_;
  CommandListEntryD3D12 entry_;
  std::vector<std::shared_ptr<const DeviceBuffer>> buffers_;
  std::vector<std::shared_ptr<const Texture>> textures_;
  std::vector<ComPtr<IUnknown>> objects_;

  TrackedObjectsD3D12(const TrackedObjectsD3D12&) = delete;
  TrackedObjectsD3D12& operator=(const TrackedObjectsD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_TRACKED_OBJECTS_D3D12_H_
