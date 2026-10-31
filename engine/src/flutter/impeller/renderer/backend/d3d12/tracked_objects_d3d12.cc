// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/tracked_objects_d3d12.h"

#include "impeller/renderer/backend/d3d12/device_buffer_d3d12.h"

namespace impeller {

TrackedObjectsD3D12::TrackedObjectsD3D12(std::shared_ptr<CommandPoolD3D12> pool,
                                         CommandListEntryD3D12 entry)
    : pool_(std::move(pool)), entry_(std::move(entry)) {}

TrackedObjectsD3D12::~TrackedObjectsD3D12() {
  // Resources first, then the list that referenced them goes back to the
  // pool.
  buffers_.clear();
  textures_.clear();
  objects_.clear();
  if (pool_ && entry_.IsValid()) {
    pool_->Recycle(std::move(entry_));
  }
}

bool TrackedObjectsD3D12::IsValid() const {
  return entry_.IsValid();
}

ID3D12GraphicsCommandList* TrackedObjectsD3D12::GetCommandList() const {
  return entry_.list.Get();
}

void TrackedObjectsD3D12::Track(std::shared_ptr<const DeviceBuffer> buffer) {
  if (!buffer) {
    return;
  }
  if (!buffers_.empty() && buffers_.back() == buffer) {
    return;
  }
  buffers_.push_back(std::move(buffer));
}

void TrackedObjectsD3D12::Track(std::shared_ptr<const Texture> texture) {
  if (!texture) {
    return;
  }
  if (!textures_.empty() && textures_.back() == texture) {
    return;
  }
  textures_.push_back(std::move(texture));
}

void TrackedObjectsD3D12::MarkBuffersDecayed() const {
  for (const auto& buffer : buffers_) {
    DeviceBufferD3D12::Cast(*buffer).MarkDecayed();
  }
}

void TrackedObjectsD3D12::Track(ComPtr<IUnknown> object) {
  if (!object) {
    return;
  }
  objects_.push_back(std::move(object));
}

}  // namespace impeller
