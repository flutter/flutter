// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/impeller/testing/readback_screenshotter.h"

#include <cstring>

#include "flutter/fml/logging.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/impeller/testing/readback_screenshot.h"
#include "impeller/core/allocator.h"
#include "impeller/core/device_buffer.h"
#include "impeller/renderer/blit_pass.h"
#include "impeller/renderer/command_buffer.h"
#include "impeller/renderer/command_queue.h"

namespace impeller {
namespace testing {

std::unique_ptr<Screenshot> ReadbackScreenshotter::MakeScreenshot(
    const std::shared_ptr<Context>& context,
    const std::shared_ptr<Texture>& texture) {
  if (!context || !texture) {
    return nullptr;
  }
  const TextureDescriptor& desc = texture->GetTextureDescriptor();
  DeviceBufferDescriptor buffer_desc;
  buffer_desc.storage_mode = StorageMode::kHostVisible;
  buffer_desc.size = desc.GetByteSizeOfBaseMipLevel();
  buffer_desc.readback = true;
  std::shared_ptr<DeviceBuffer> device_buffer =
      context->GetResourceAllocator()->CreateBuffer(buffer_desc);
  if (!device_buffer) {
    FML_LOG(ERROR) << "Could not create the screenshot readback buffer.";
    return nullptr;
  }
  auto command_buffer = context->CreateCommandBuffer();
  if (!command_buffer) {
    return nullptr;
  }
  auto blit_pass = command_buffer->CreateBlitPass();
  if (!blit_pass || !blit_pass->AddCopy(texture, device_buffer) ||
      !blit_pass->EncodeCommands()) {
    FML_LOG(ERROR) << "Could not encode the screenshot readback.";
    return nullptr;
  }
  fml::AutoResetWaitableEvent latch;
  bool completed = false;
  if (!context->GetCommandQueue()
           ->Submit({command_buffer},
                    [&latch, &completed](CommandBuffer::Status status) {
                      completed = status == CommandBuffer::Status::kCompleted;
                      latch.Signal();
                    })
           .ok()) {
    FML_LOG(ERROR) << "Could not submit the screenshot readback.";
    return nullptr;
  }
  latch.Wait();
  if (!completed) {
    return nullptr;
  }
  device_buffer->Invalidate();
  const uint8_t* contents = device_buffer->OnGetContents();
  if (!contents) {
    return nullptr;
  }
  std::vector<uint8_t> pixels(buffer_desc.size);
  ::memcpy(pixels.data(), contents, buffer_desc.size);
  return std::make_unique<ReadbackScreenshot>(
      std::move(pixels), desc.size.width, desc.size.height, desc.format);
}

}  // namespace testing
}  // namespace impeller
