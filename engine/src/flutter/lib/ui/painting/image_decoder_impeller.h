// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_LIB_UI_PAINTING_IMAGE_DECODER_IMPELLER_H_
#define FLUTTER_LIB_UI_PAINTING_IMAGE_DECODER_IMPELLER_H_

#include <future>

#include "flutter/fml/macros.h"
#include "flutter/lib/ui/painting/image_decoder.h"
#include "impeller/core/formats.h"
#include "impeller/geometry/size.h"
#include "impeller/renderer/capabilities.h"
#include "third_party/abseil-cpp/absl/status/statusor.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "third_party/skia/include/core/SkImageInfo.h"

namespace impeller {
class Context;
class Allocator;
class DeviceBuffer;
}  // namespace impeller

namespace flutter {

class ImpellerAllocator : public SkBitmap::Allocator {
 public:
  /// @param host_reads Whether the CPU will read the pixels back after
  ///        writing them, for example when Skia converts color spaces in
  ///        place. Such buffers request host-cached memory, because reading
  ///        from write-combined memory is very slow.
  explicit ImpellerAllocator(std::shared_ptr<impeller::Allocator> allocator,
                             bool host_reads = false);

  ~ImpellerAllocator() = default;

  // |Allocator|
  bool allocPixelRef(SkBitmap* bitmap) override;

  std::shared_ptr<impeller::DeviceBuffer> GetDeviceBuffer() const;

 private:
  std::shared_ptr<impeller::Allocator> allocator_;
  std::shared_ptr<impeller::DeviceBuffer> buffer_;
  bool host_reads_ = false;
};

class ImageDecoderImpeller final : public ImageDecoder {
 public:
  ImageDecoderImpeller(
      const TaskRunners& runners,
      std::shared_ptr<fml::ConcurrentTaskRunner> concurrent_task_runner,
      const fml::WeakPtr<IOManager>& io_manager,
      bool supports_wide_gamut,
      const std::shared_ptr<fml::SyncSwitch>& gpu_disabled_switch);

  ~ImageDecoderImpeller() override;

  static std::optional<impeller::PixelFormat> ToPixelFormat(SkColorType type);

  // |ImageDecoder|
  void Decode(fml::RefPtr<ImageDescriptor> descriptor,
              const Options& options,
              const ImageResult& result) override;

  struct ImageInfo {
    impeller::ISize size;
    impeller::PixelFormat format = impeller::PixelFormat::kUnknown;
  };

  struct DecompressResult {
    std::shared_ptr<impeller::DeviceBuffer> device_buffer;
    ImageInfo image_info;
    std::optional<SkImageInfo> resize_info;
  };

  /// @brief Shrinks |target_size| by a single factor, keeping its aspect
  ///        ratio, so that it fits within |max_texture_size|. Each side stays
  ///        at least one pixel. A size that already fits is returned as is.
  static SkISize ClampToMaxTextureSize(SkISize target_size,
                                       impeller::ISize max_texture_size);

  static absl::StatusOr<DecompressResult> DecompressTexture(
      ImageDescriptor* descriptor,
      const ImageDecoder::Options& options,
      impeller::ISize max_texture_size,
      bool supports_wide_gamut,
      const std::shared_ptr<const impeller::Capabilities>& capabilities,
      const std::shared_ptr<impeller::Allocator>& allocator);

  /// @brief Create a device private texture from the provided host buffer.
  ///
  /// @param result     The image result closure that accepts the DlImage and
  ///                   any encoding error messages.
  /// @param context    The Impeller graphics context.
  /// @param buffer     A host buffer containing the image to be uploaded.
  /// @param image_info Format information about the particular image.
  /// @param bitmap      A bitmap containg the image to be uploaded.
  /// @param gpu_disabled_switch Whether the GPU is available command encoding.
  static void UploadTextureToPrivate(
      ImageResult result,
      const std::shared_ptr<impeller::Context>& context,
      const std::shared_ptr<impeller::DeviceBuffer>& buffer,
      const ImageInfo& image_info,
      const std::optional<SkImageInfo>& resize_info,
      const std::shared_ptr<const fml::SyncSwitch>& gpu_disabled_switch);

  /// @brief Create a texture from the provided bitmap.
  /// @param context     The Impeller graphics context.
  /// @param bitmap      A bitmap containg the image to be uploaded.
  /// @return            A DlImage.
  static std::pair<sk_sp<DlImage>, std::string> UploadTextureToStorage(
      const std::shared_ptr<impeller::Context>& context,
      std::shared_ptr<SkBitmap> bitmap);

 private:
  using FutureContext = std::shared_future<std::shared_ptr<impeller::Context>>;
  FutureContext context_;

  /// Whether wide gamut rendering has been enabled (but not necessarily whether
  /// or not it is supported).
  const bool wide_gamut_enabled_;
  std::shared_ptr<fml::SyncSwitch> gpu_disabled_switch_;

  /// Only call this method if the GPU is available.
  static std::pair<sk_sp<DlImage>, std::string> UnsafeUploadTextureToPrivate(
      const std::shared_ptr<impeller::Context>& context,
      const std::shared_ptr<impeller::DeviceBuffer>& buffer,
      const ImageInfo& image_info,
      const std::optional<SkImageInfo>& resize_info);

  FML_DISALLOW_COPY_AND_ASSIGN(ImageDecoderImpeller);
};

}  // namespace flutter

#endif  // FLUTTER_LIB_UI_PAINTING_IMAGE_DECODER_IMPELLER_H_
