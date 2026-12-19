// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_TESTING_READBACK_SCREENSHOT_H_
#define FLUTTER_IMPELLER_TESTING_READBACK_SCREENSHOT_H_

#include <memory>
#include <vector>

#include "flutter/impeller/testing/screenshot.h"
#include "impeller/core/formats.h"
#include "impeller/core/texture.h"
#include "impeller/renderer/context.h"

namespace impeller {
namespace testing {

/// A screenshot whose pixels were read back from a texture with the generic
/// `BlitPass` texture-to-buffer copy, and that can be encoded as a PNG on any
/// platform.
class ReadbackScreenshot : public Screenshot {
 public:
  /// Copies the base mip level of `texture` into host memory and wraps it in
  /// a screenshot. Blocks until the copy has completed on the GPU.
  ///
  /// Returns nullptr if the readback fails or the pixel format of the texture
  /// can't be encoded.
  static std::unique_ptr<ReadbackScreenshot> MakeFromTexture(
      const std::shared_ptr<Context>& context,
      const std::shared_ptr<Texture>& texture);

  ReadbackScreenshot(std::vector<uint8_t> pixels,
                     size_t width,
                     size_t height,
                     size_t bytes_per_row,
                     PixelFormat format);

  ~ReadbackScreenshot() override;

  // |Screenshot|
  const uint8_t* GetBytes() const override;

  // |Screenshot|
  size_t GetHeight() const override;

  // |Screenshot|
  size_t GetWidth() const override;

  // |Screenshot|
  size_t GetBytesPerRow() const override;

  // |Screenshot|
  bool WriteToPNG(const std::string& path) const override;

 private:
  std::vector<uint8_t> pixels_;
  size_t width_ = 0;
  size_t height_ = 0;
  size_t bytes_per_row_ = 0;
  PixelFormat format_ = PixelFormat::kUnknown;

  ReadbackScreenshot(const ReadbackScreenshot&) = delete;

  ReadbackScreenshot& operator=(const ReadbackScreenshot&) = delete;
};

}  // namespace testing
}  // namespace impeller

#endif  // FLUTTER_IMPELLER_TESTING_READBACK_SCREENSHOT_H_
