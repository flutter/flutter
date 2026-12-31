// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/gles/allocator_gles.h"

#include <memory>

#include "impeller/base/allocation.h"
#include "impeller/base/config.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/gles/device_buffer_gles.h"
#include "impeller/renderer/backend/gles/texture_gles.h"

namespace impeller {

AllocatorGLES::AllocatorGLES(std::shared_ptr<ReactorGLES> reactor)
    : reactor_(std::move(reactor)), is_valid_(true) {}

// |Allocator|
AllocatorGLES::~AllocatorGLES() = default;

// |Allocator|
bool AllocatorGLES::IsValid() const {
  return is_valid_;
}

// |Allocator|
std::shared_ptr<DeviceBuffer> AllocatorGLES::OnCreateBuffer(
    const DeviceBufferDescriptor& desc) {
  auto backing_store = std::make_unique<Allocation>();
  if (!backing_store->Truncate(Bytes{desc.size})) {
    return nullptr;
  }
  return std::make_shared<DeviceBufferGLES>(desc,                     //
                                            reactor_,                 //
                                            std::move(backing_store)  //
  );
}

// |Allocator|
std::shared_ptr<Texture> AllocatorGLES::OnCreateTexture(
    const TextureDescriptor& desc,
    bool threadsafe) {
  if (desc.type == TextureType::kTexture3D) {
    VALIDATION_LOG << "3D textures are not supported on OpenGL ES.";
    return nullptr;
  }
  return std::make_shared<TextureGLES>(reactor_, desc, threadsafe);
}

// |Allocator|
ISize AllocatorGLES::GetMaxTextureSizeSupported() const {
  return reactor_->GetProcTable().GetCapabilities()->max_texture_size;
}

}  // namespace impeller
