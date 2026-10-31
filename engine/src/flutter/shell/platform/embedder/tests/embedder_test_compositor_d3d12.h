// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_EMBEDDER_TESTS_EMBEDDER_TEST_COMPOSITOR_D3D12_H_
#define FLUTTER_SHELL_PLATFORM_EMBEDDER_TESTS_EMBEDDER_TEST_COMPOSITOR_D3D12_H_

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/embedder/tests/embedder_test_compositor.h"
#include "flutter/testing/test_d3d12_context.h"

namespace flutter {
namespace testing {

/// Composites the layers on the CPU, reading each backing store texture back
/// through the test device. There is no Skia Direct3D 12 backend to do it on
/// the GPU.
class EmbedderTestCompositorD3D12 : public EmbedderTestCompositor {
 public:
  EmbedderTestCompositorD3D12(DlISize surface_size,
                              fml::RefPtr<TestD3D12Context> d3d12_context);

  ~EmbedderTestCompositorD3D12() override;

  void SetRenderTargetType(
      EmbedderTestBackingStoreProducer::RenderTargetType type,
      FlutterSoftwarePixelFormat software_pixfmt) override;

 private:
  fml::RefPtr<TestD3D12Context> d3d12_context_;

  bool UpdateOffscrenComposition(const FlutterLayer** layers,
                                 size_t layers_count) override;

  FML_DISALLOW_COPY_AND_ASSIGN(EmbedderTestCompositorD3D12);
};

}  // namespace testing
}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_EMBEDDER_TESTS_EMBEDDER_TEST_COMPOSITOR_D3D12_H_
