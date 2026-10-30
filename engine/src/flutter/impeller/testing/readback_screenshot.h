// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_TESTING_READBACK_SCREENSHOT_H_
#define FLUTTER_IMPELLER_TESTING_READBACK_SCREENSHOT_H_

#include <cstdint>
#include <vector>

#include "flutter/impeller/testing/screenshot.h"
#include "impeller/core/formats.h"

namespace impeller {
namespace testing {

/// A screenshot held as premultiplied RGBA bytes read back from the GPU, with
/// PNG encoding through Skia so it works on every platform.
class ReadbackScreenshot : public Screenshot {
 public:
  /// Takes tightly packed pixels in `format`, which must be an 8 bit per
  /// channel RGBA or BGRA format. BGRA pixels are swizzled to RGBA.
  ReadbackScreenshot(std::vector<uint8_t> pixels,
                     size_t width,
                     size_t height,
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

  ReadbackScreenshot(const ReadbackScreenshot&) = delete;
  ReadbackScreenshot& operator=(const ReadbackScreenshot&) = delete;
};

}  // namespace testing
}  // namespace impeller

#endif  // FLUTTER_IMPELLER_TESTING_READBACK_SCREENSHOT_H_
