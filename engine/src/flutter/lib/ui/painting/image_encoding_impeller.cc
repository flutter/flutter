// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/lib/ui/painting/image_encoding_impeller.h"

#include "flutter/display_list/geometry/dl_geometry_conversions.h"
#include "flutter/impeller/display_list/dl_image_impeller.h"
#include "flutter/lib/ui/painting/image.h"
#include "impeller/core/device_buffer.h"
#include "impeller/core/formats.h"
#include "impeller/display_list/aiks_context.h"
#include "impeller/renderer/command_buffer.h"
#include "impeller/renderer/context.h"
#include "third_party/abseil-cpp/absl/status/status.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "third_party/skia/include/core/SkImage.h"

namespace flutter {
namespace {

std::optional<SkColorType> ToSkColorType(impeller::PixelFormat format) {
  switch (format) {
    case impeller::PixelFormat::kR8G8B8A8UNormInt:
      return SkColorType::kRGBA_8888_SkColorType;
    case impeller::PixelFormat::kR16G16B16A16Float:
      return SkColorType::kRGBA_F16_SkColorType;
    case impeller::PixelFormat::kB8G8R8A8UNormInt:
      return SkColorType::kBGRA_8888_SkColorType;
    case impeller::PixelFormat::kB10G10R10XR:
      return SkColorType::kBGR_101010x_XR_SkColorType;
    case impeller::PixelFormat::kB10G10R10A10XR:
      return SkColorType::kBGRA_10101010_XR_SkColorType;
    case impeller::PixelFormat::kR32G32B32A32Float:
      return SkColorType::kRGBA_F32_SkColorType;
    default:
      return std::nullopt;
  }
}

struct ReadbackPixels {
  // Keeps ContextVK (and therefore the VMA mapping) alive until Skia releases
  // the pixels. Declared before |buffer| so |buffer| is destroyed before
  // |context| in ~ReadbackPixels(). The image is transient: it lives for one
  // IO-thread encode and is never handed to Dart.
  std::shared_ptr<impeller::Context> context;
  std::shared_ptr<impeller::DeviceBuffer> buffer;
};

sk_sp<SkImage> ConvertBufferToSkImage(
    std::shared_ptr<impeller::DeviceBuffer> buffer,
    std::shared_ptr<impeller::Context> context,
    uint8_t* contents,
    SkColorType color_type,
    SkISize dimensions) {
  SkImageInfo image_info = SkImageInfo::Make(dimensions, color_type,
                                             SkAlphaType::kPremul_SkAlphaType);
  SkBitmap bitmap;
  auto func = [](void* addr, void* ctx) {
    delete static_cast<ReadbackPixels*>(ctx);
  };
  auto bytes_per_pixel = image_info.bytesPerPixel();
  bitmap.installPixels(
      image_info, contents, dimensions.width() * bytes_per_pixel, func,
      new ReadbackPixels{std::move(context), std::move(buffer)});
  bitmap.setImmutable();

  return SkImages::RasterFromBitmap(bitmap);
}

[[nodiscard]] absl::Status DoConvertImageToRasterImpeller(
    const sk_sp<DlImage>& dl_image,
    const std::function<void(absl::StatusOr<sk_sp<SkImage>>)>& encode_task,
    const fml::TaskRunnerAffineWeakPtr<SnapshotDelegate>& snapshot_delegate,
    const std::shared_ptr<const fml::SyncSwitch>& is_gpu_disabled_sync_switch,
    const std::shared_ptr<impeller::Context>& impeller_context) {
  absl::Status result;
  is_gpu_disabled_sync_switch->Execute(
      fml::SyncSwitch::Handlers()
          .SetIfTrue([&result] {
            result = absl::Status(absl::StatusCode::kUnavailable,
                                  "GPU unavailable.");
          })
          .SetIfFalse(
              [&dl_image, &encode_task, &snapshot_delegate, &impeller_context] {
                ImageEncodingImpeller::ConvertDlImageToSkImage(
                    dl_image, encode_task, snapshot_delegate, impeller_context);
              }));
  return result;
}

/// Same as `DoConvertImageToRasterImpeller` but it will attempt to retry the
/// operation if `DoConvertImageToRasterImpeller` returns kUnavailable when the
/// GPU becomes available again.
void DoConvertImageToRasterImpellerWithRetry(
    const sk_sp<DlImage>& dl_image,
    std::function<void(absl::StatusOr<sk_sp<SkImage>>)>&& encode_task,
    const fml::TaskRunnerAffineWeakPtr<SnapshotDelegate>& snapshot_delegate,
    const std::shared_ptr<const fml::SyncSwitch>& is_gpu_disabled_sync_switch,
    const std::shared_ptr<impeller::Context>& impeller_context,
    const fml::RefPtr<fml::TaskRunner>& retry_runner) {
  absl::Status status = DoConvertImageToRasterImpeller(
      dl_image, encode_task, snapshot_delegate, is_gpu_disabled_sync_switch,
      impeller_context);
  if (!status.ok()) {
    // If the conversion failed because of the GPU is unavailable, store the
    // task on the Context so it can be executed when the GPU becomes available.
    if (status.code() == absl::StatusCode::kUnavailable) {
      impeller_context->StoreTaskForGPU(
          [dl_image, encode_task, snapshot_delegate,
           is_gpu_disabled_sync_switch, impeller_context,
           retry_runner]() mutable {
            auto retry_task = [dl_image, encode_task = std::move(encode_task),
                               snapshot_delegate, is_gpu_disabled_sync_switch,
                               impeller_context] {
              absl::Status retry_status = DoConvertImageToRasterImpeller(
                  dl_image, encode_task, snapshot_delegate,
                  is_gpu_disabled_sync_switch, impeller_context);
              if (!retry_status.ok()) {
                // The retry failed for some reason, maybe the GPU became
                // unavailable again. Don't retry again, just fail in this case.
                encode_task(retry_status);
              }
            };
            // If a `retry_runner` is specified, post the retry to it, otherwise
            // execute it directly.
            if (retry_runner) {
              retry_runner->PostTask(retry_task);
            } else {
              retry_task();
            }
          },
          [encode_task]() {
            encode_task(absl::Status(absl::StatusCode::kUnavailable,
                                     "GPU unavailable."));
          });
    } else {
      // Pass on errors that are not `kUnavailable`.
      encode_task(status);
    }
  }
}

}  // namespace

void ImageEncodingImpeller::ConvertDlImageToSkImage(
    const sk_sp<DlImage>& dl_image,
    std::function<void(absl::StatusOr<sk_sp<SkImage>>)> encode_task,
    const fml::TaskRunnerAffineWeakPtr<SnapshotDelegate>& snapshot_delegate,
    const std::shared_ptr<impeller::Context>& impeller_context) {
  auto impeller_image = dl_image->asImpellerImage();
  if (!impeller_image) {
    encode_task(absl::Status(absl::StatusCode::kFailedPrecondition,
                             "Image is not an Impeller image."));
    return;
  }
  if (impeller_context == nullptr) {
    encode_task(absl::Status(absl::StatusCode::kFailedPrecondition,
                             "Impeller context was null."));
    return;
  }

  std::shared_ptr<impeller::AiksContext> aiks_context =
      snapshot_delegate ? snapshot_delegate->GetAiksContext() : nullptr;
  std::unique_ptr<impeller::AiksContext> fallback_aiks_context;
  if (!aiks_context) {
    fallback_aiks_context =
        std::make_unique<impeller::AiksContext>(impeller_context, nullptr);
    aiks_context = {fallback_aiks_context.get(), [](auto*) {}};
  }
  auto texture =
      impeller_image->GetImpellerTexture(aiks_context->GetContentContext());

  if (texture == nullptr) {
    encode_task(
        absl::Status(absl::StatusCode::kFailedPrecondition, "Image was null."));
    return;
  }

  // Use the size of the texture allocated by the Impeller back end (which may
  // differ from the original image size).
  auto dimensions = DlISize(texture->GetSize());
  auto color_type = ToSkColorType(texture->GetTextureDescriptor().format);

  if (dimensions.IsEmpty()) {
    encode_task(absl::Status(absl::StatusCode::kFailedPrecondition,
                             "Image dimensions were empty."));
    return;
  }

  if (!color_type.has_value()) {
    encode_task(absl::Status(absl::StatusCode::kUnimplemented,
                             "Failed to get color type from pixel format."));
    return;
  }

  // Ensure that this thread has a context that can execute rendering
  // commands.  The thread may not already have a context if the raster
  // task runner was assigned to a new thread and no previous rendering
  // task has run on that thread.
  if (snapshot_delegate) {
    if (!snapshot_delegate->MakeRenderContextCurrent()) {
      encode_task(absl::Status(absl::StatusCode::kFailedPrecondition,
                               "Failed to bind the render context."));
      return;
    }
  }

  impeller::DeviceBufferDescriptor buffer_desc;
  buffer_desc.storage_mode = impeller::StorageMode::kHostVisible;
  buffer_desc.readback = true;  // set to false for testing.
  buffer_desc.size =
      texture->GetTextureDescriptor().GetByteSizeOfBaseMipLevel();
  auto buffer =
      impeller_context->GetResourceAllocator()->CreateBuffer(buffer_desc);
  if (!buffer) {
    encode_task(absl::Status(absl::StatusCode::kUnimplemented,
                             "Failed to allocate destination buffer."));
    return;
  }

  auto command_buffer = impeller_context->CreateCommandBuffer();
  command_buffer->SetLabel("BlitTextureToBuffer Command Buffer");
  auto pass = command_buffer->CreateBlitPass();
  pass->SetLabel("BlitTextureToBuffer Blit Pass");
  pass->AddCopy(texture, buffer);
  pass->EncodeCommands();
  // Capture Context weakly so FenceWaiterVK never pins ContextVK while waiting
  // or drops the last ContextVK reference on error paths (which would self-join
  // FenceWaiterVK::Terminate()).
  std::weak_ptr<impeller::Context> weak_context = impeller_context;
  auto completion = [buffer = std::move(buffer),
                     weak_context = std::move(weak_context),
                     color_type = color_type.value(), dimensions,
                     encode_task = std::move(encode_task)](
                        impeller::CommandBuffer::Status status) mutable {
    if (status != impeller::CommandBuffer::Status::kCompleted) {
      encode_task(absl::Status(absl::StatusCode::kUnknown, ""));
      return;
    }
    buffer->Invalidate();
    uint8_t* contents = buffer->OnGetContents();
    if (!contents) {
      encode_task(absl::Status(absl::StatusCode::kUnavailable,
                               "Readback buffer was invalidated."));
      return;
    }
    auto context = weak_context.lock();
    if (!context) {
      encode_task(absl::Status(absl::StatusCode::kUnavailable,
                               "Impeller context was destroyed."));
      return;
    }
    auto sk_image =
        ConvertBufferToSkImage(std::move(buffer), std::move(context), contents,
                               color_type, ToSkISize(dimensions));
    encode_task(std::move(sk_image));
  };

  if (!impeller_context->GetCommandQueue()
           ->Submit({command_buffer}, completion)
           .ok()) {
    FML_LOG(ERROR) << "Failed to submit commands.";
  }

  impeller_context->DisposeThreadLocalCachedResources();
}

void ImageEncodingImpeller::ConvertImageToRaster(
    const sk_sp<DlImage>& dl_image,
    std::function<void(absl::StatusOr<sk_sp<SkImage>>)> encode_task,
    const fml::RefPtr<fml::TaskRunner>& raster_task_runner,
    const fml::RefPtr<fml::TaskRunner>& io_task_runner,
    const fml::TaskRunnerAffineWeakPtr<SnapshotDelegate>& snapshot_delegate,
    const std::shared_ptr<const fml::SyncSwitch>& is_gpu_disabled_sync_switch,
    const std::shared_ptr<impeller::Context>& impeller_context) {
  auto original_encode_task = std::move(encode_task);
  encode_task = [original_encode_task = std::move(original_encode_task),
                 io_task_runner](absl::StatusOr<sk_sp<SkImage>> image) mutable {
    fml::TaskRunner::RunNowOrPostTask(
        io_task_runner,
        [original_encode_task = std::move(original_encode_task),
         image = std::move(image)]() { original_encode_task(image); });
  };

  // Check whether the image can be read back on the current (IO) thread.
  // - Images owned by the raster context can't be read back on the IO thread.
  // - On OpenGLES, do not read back on the IO thread because it may result in
  //   deadlocks on some drivers if the raster thread uses the same texture
  //   (https://github.com/flutter/flutter/issues/193428).
  const bool is_opengles =
      impeller_context && impeller_context->GetBackendType() ==
                              impeller::Context::BackendType::kOpenGLES;
  if (dl_image->owning_context() != DlImage::OwningContext::kRaster &&
      !is_opengles) {
    DoConvertImageToRasterImpellerWithRetry(
        dl_image, std::move(encode_task),
        /*snapshot_delegate=*/{}, is_gpu_disabled_sync_switch, impeller_context,
        /*retry_runner=*/nullptr);
    return;
  }

  // Read back the image on the raster thread.
  raster_task_runner->PostTask([dl_image, encode_task = std::move(encode_task),
                                io_task_runner, snapshot_delegate,
                                is_gpu_disabled_sync_switch, impeller_context,
                                raster_task_runner]() mutable {
    DoConvertImageToRasterImpellerWithRetry(
        dl_image, std::move(encode_task), snapshot_delegate,
        is_gpu_disabled_sync_switch, impeller_context, raster_task_runner);
  });
}

int ImageEncodingImpeller::GetColorSpace(
    const std::shared_ptr<impeller::Texture>& texture) {
  const impeller::TextureDescriptor& desc = texture->GetTextureDescriptor();
  switch (desc.format) {
    case impeller::PixelFormat::kB10G10R10XR:  // intentional_fallthrough
    case impeller::PixelFormat::kR16G16B16A16Float:
      return ColorSpace::kExtendedSRGB;
    default:
      return ColorSpace::kSRGB;
  }
}

}  // namespace flutter
