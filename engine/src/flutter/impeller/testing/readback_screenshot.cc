// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/impeller/testing/readback_screenshot.h"

#include <utility>

#include "flutter/fml/logging.h"
#include "third_party/skia/include/core/SkImageInfo.h"
#include "third_party/skia/include/core/SkPixmap.h"
#include "third_party/skia/include/core/SkStream.h"
#include "third_party/skia/include/encode/SkPngEncoder.h"

namespace impeller {
namespace testing {

ReadbackScreenshot::ReadbackScreenshot(std::vector<uint8_t> pixels,
                                       size_t width,
                                       size_t height,
                                       PixelFormat format)
    : pixels_(std::move(pixels)), width_(width), height_(height) {
  switch (format) {
    case PixelFormat::kR8G8B8A8UNormInt:
    case PixelFormat::kR8G8B8A8UNormIntSRGB:
      break;
    case PixelFormat::kB8G8R8A8UNormInt:
    case PixelFormat::kB8G8R8A8UNormIntSRGB:
      for (size_t i = 0; i + 3 < pixels_.size(); i += 4) {
        std::swap(pixels_[i], pixels_[i + 2]);
      }
      break;
    default:
      FML_LOG(ERROR) << "Unsupported screenshot format "
                     << PixelFormatToString(format);
      pixels_.clear();
      break;
  }
}

ReadbackScreenshot::~ReadbackScreenshot() = default;

const uint8_t* ReadbackScreenshot::GetBytes() const {
  return pixels_.empty() ? nullptr : pixels_.data();
}

size_t ReadbackScreenshot::GetHeight() const {
  return height_;
}

size_t ReadbackScreenshot::GetWidth() const {
  return width_;
}

size_t ReadbackScreenshot::GetBytesPerRow() const {
  return width_ * 4u;
}

bool ReadbackScreenshot::WriteToPNG(const std::string& path) const {
  if (pixels_.empty()) {
    return false;
  }
  const SkImageInfo info =
      SkImageInfo::Make(static_cast<int>(width_), static_cast<int>(height_),
                        kRGBA_8888_SkColorType, kPremul_SkAlphaType);
  const SkPixmap pixmap(info, pixels_.data(), GetBytesPerRow());
  SkFILEWStream stream(path.c_str());
  if (!stream.isValid()) {
    FML_LOG(ERROR) << "Could not open " << path << " for writing.";
    return false;
  }
  return SkPngEncoder::Encode(&stream, pixmap, SkPngEncoder::Options{});
}

}  // namespace testing
}  // namespace impeller
