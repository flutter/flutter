// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/impeller/testing/screenshotter.h"

namespace impeller {
namespace testing {

#ifndef FML_OS_MACOSX
std::unique_ptr<Screenshot> Screenshotter::MakeMetalScreenshot(
    std::shared_ptr<Context>& context,
    const std::shared_ptr<Texture>& texture) {
  FML_LOG(INFO) << "Screenshot not supported for Metal on this platform";
  return nullptr;
}

std::unique_ptr<Screenshot> Screenshotter::MakeOpenGLScreenshot(
    std::shared_ptr<Context>& context,
    const std::shared_ptr<Texture>& texture) {
  FML_LOG(INFO) << "Screenshot not supported for OpenGL on this platform";
  return nullptr;
}

std::unique_ptr<Screenshot> Screenshotter::MakeVulkanScreenshot(
    std::shared_ptr<Context>& context,
    const std::shared_ptr<Texture>& texture) {
  FML_LOG(INFO) << "Screenshot not supported for Vulkan on this platform";
  return nullptr;
}
#endif  // FML_OS_MACOSX

// TODO(d3d12): read the texture back through a blit pass and encode a PNG so
// the golden tests can run on Windows.
std::unique_ptr<Screenshot> Screenshotter::MakeD3D12Screenshot(
    std::shared_ptr<Context>& context,
    const std::shared_ptr<Texture>& texture) {
  FML_LOG(INFO) << "Screenshot not supported for D3D12 yet";
  return nullptr;
}

std::unique_ptr<Screenshot> Screenshotter::MakeScreenshot(
    std::shared_ptr<Context>& context,
    const std::shared_ptr<Texture>& texture) {
  if (!context || !texture) {
    return nullptr;
  }
  switch (context->GetBackendType()) {
    case Context::BackendType::kMetal:
      return MakeMetalScreenshot(context, texture);

    case Context::BackendType::kOpenGLES:
      return MakeOpenGLScreenshot(context, texture);

    case Context::BackendType::kVulkan:
      return MakeVulkanScreenshot(context, texture);
    case Context::BackendType::kD3D12:
      return MakeD3D12Screenshot(context, texture);
  }
}

}  // namespace testing
}  // namespace impeller
