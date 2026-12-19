// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/impeller/testing/readback_screenshot.h"

#include <atomic>
#include <optional>
#include <utility>

#include "flutter/fml/logging.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/fml/time/time_delta.h"
#include "impeller/core/allocator.h"
#include "impeller/core/device_buffer.h"
#include "impeller/core/device_buffer_descriptor.h"
#include "impeller/renderer/blit_pass.h"
#include "impeller/renderer/command_buffer.h"
#include "impeller/renderer/command_queue.h"
#include "third_party/skia/include/core/SkImageInfo.h"
#include "third_party/skia/include/core/SkPixmap.h"
#include "third_party/skia/include/core/SkStream.h"
#include "third_party/skia/include/encode/SkPngEncoder.h"

namespace impeller {
namespace testing {

namespace {

/// How long to wait for the GPU to finish the readback before giving up.
constexpr fml::TimeDelta kReadbackTimeout = fml::TimeDelta::FromSeconds(30);

std::optional<SkColorType> ToSkColorType(PixelFormat format) {
  switch (format) {
    case PixelFormat::kR8G8B8A8UNormInt:
    case PixelFormat::kR8G8B8A8UNormIntSRGB:
      return kRGBA_8888_SkColorType;
    case PixelFormat::kB8G8R8A8UNormInt:
    case PixelFormat::kB8G8R8A8UNormIntSRGB:
      return kBGRA_8888_SkColorType;
    default:
      return std::nullopt;
  }
}

/// State shared with the completion callback, which may outlive the call to
/// `MakeFromTexture` if the readback times out.
struct ReadbackState {
  fml::AutoResetWaitableEvent latch;
  std::atomic<bool> completed = false;
};

/// Submits `command_buffer` and blocks until it has completed. Returns false
/// if it fails or doesn't complete within `kReadbackTimeout`.
bool SubmitAndWait(const Context& context,
                   const std::shared_ptr<CommandBuffer>& command_buffer) {
  auto state = std::make_shared<ReadbackState>();
  absl::Status status = context.GetCommandQueue()->Submit(
      {command_buffer}, [state](CommandBuffer::Status status) {
        state->completed = status == CommandBuffer::Status::kCompleted;
        state->latch.Signal();
      });
  if (!status.ok()) {
    FML_LOG(ERROR) << "Could not submit the readback: " << status;
    return false;
  }
  if (state->latch.WaitWithTimeout(kReadbackTimeout)) {
    FML_LOG(ERROR) << "Timed out waiting for the readback to complete.";
    return false;
  }
  if (!state->completed) {
    FML_LOG(ERROR) << "The readback command buffer did not complete.";
    return false;
  }
  return true;
}

}  // namespace

std::unique_ptr<ReadbackScreenshot> ReadbackScreenshot::MakeFromTexture(
    const std::shared_ptr<Context>& context,
    const std::shared_ptr<Texture>& texture) {
  if (!context || !texture) {
    return nullptr;
  }
  const TextureDescriptor& texture_desc = texture->GetTextureDescriptor();
  if (!ToSkColorType(texture_desc.format).has_value()) {
    FML_LOG(ERROR) << "Can't make a screenshot of a texture with format "
                   << PixelFormatToString(texture_desc.format);
    return nullptr;
  }

  DeviceBufferDescriptor buffer_desc;
  buffer_desc.storage_mode = StorageMode::kHostVisible;
  buffer_desc.size = texture_desc.GetByteSizeOfBaseMipLevel();
  buffer_desc.readback = true;
  std::shared_ptr<DeviceBuffer> device_buffer =
      context->GetResourceAllocator()->CreateBuffer(buffer_desc);
  if (!device_buffer) {
    FML_LOG(ERROR) << "Could not allocate the readback buffer.";
    return nullptr;
  }

  std::shared_ptr<CommandBuffer> command_buffer =
      context->CreateCommandBuffer();
  if (!command_buffer) {
    return nullptr;
  }
  command_buffer->SetLabel("Screenshot Readback Command Buffer");
  std::shared_ptr<BlitPass> blit_pass = command_buffer->CreateBlitPass();
  if (!blit_pass || !blit_pass->AddCopy(texture, device_buffer) ||
      !blit_pass->EncodeCommands()) {
    FML_LOG(ERROR) << "Could not encode the readback blit pass.";
    return nullptr;
  }
  if (!SubmitAndWait(*context, command_buffer)) {
    return nullptr;
  }

  device_buffer->Invalidate();
  const uint8_t* contents = device_buffer->OnGetContents();
  if (!contents) {
    return nullptr;
  }
  std::vector<uint8_t> pixels(contents, contents + buffer_desc.size);
  return std::make_unique<ReadbackScreenshot>(
      std::move(pixels), texture_desc.size.width, texture_desc.size.height,
      texture_desc.GetBytesPerRow(), texture_desc.format);
}

ReadbackScreenshot::ReadbackScreenshot(std::vector<uint8_t> pixels,
                                       size_t width,
                                       size_t height,
                                       size_t bytes_per_row,
                                       PixelFormat format)
    : pixels_(std::move(pixels)),
      width_(width),
      height_(height),
      bytes_per_row_(bytes_per_row),
      format_(format) {
  FML_CHECK(pixels_.size() >= bytes_per_row_ * height_);
}

ReadbackScreenshot::~ReadbackScreenshot() = default;

const uint8_t* ReadbackScreenshot::GetBytes() const {
  return pixels_.data();
}

size_t ReadbackScreenshot::GetHeight() const {
  return height_;
}

size_t ReadbackScreenshot::GetWidth() const {
  return width_;
}

size_t ReadbackScreenshot::GetBytesPerRow() const {
  return bytes_per_row_;
}

bool ReadbackScreenshot::WriteToPNG(const std::string& path) const {
  std::optional<SkColorType> color_type = ToSkColorType(format_);
  if (!color_type.has_value()) {
    return false;
  }
  // Impeller renders with premultiplied alpha. The encoder unpremultiplies.
  SkImageInfo info =
      SkImageInfo::Make(static_cast<int>(width_), static_cast<int>(height_),
                        color_type.value(), kPremul_SkAlphaType);
  SkPixmap pixmap(info, pixels_.data(), bytes_per_row_);
  SkFILEWStream stream(path.c_str());
  if (!stream.isValid()) {
    FML_LOG(ERROR) << "Could not open " << path << " for writing.";
    return false;
  }
  return SkPngEncoder::Encode(&stream, pixmap, {});
}

}  // namespace testing
}  // namespace impeller
