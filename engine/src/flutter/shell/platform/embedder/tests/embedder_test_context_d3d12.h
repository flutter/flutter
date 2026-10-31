// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_EMBEDDER_TESTS_EMBEDDER_TEST_CONTEXT_D3D12_H_
#define FLUTTER_SHELL_PLATFORM_EMBEDDER_TESTS_EMBEDDER_TEST_CONTEXT_D3D12_H_

#include <memory>

#include "flutter/shell/platform/embedder/tests/embedder_test_context.h"
#include "flutter/testing/test_d3d12_context.h"
#include "flutter/testing/test_d3d12_surface.h"
#include "gmock/gmock.h"

namespace flutter {
namespace testing {

class EmbedderTestContextD3D12 : public EmbedderTestContext {
 public:
  explicit EmbedderTestContextD3D12(std::string assets_path = "");

  ~EmbedderTestContextD3D12() override;

  // |EmbedderTestContext|
  EmbedderTestContextType GetContextType() const override;

  // |EmbedderTestContext|
  size_t GetSurfacePresentCount() const override;

  FlutterD3D12Texture GetNextTexture(const DlISize& size);

  bool PresentTexture(const FlutterD3D12Texture& texture);

  ::testing::MockFunction<void()>& PresentCallbackMock() {
    return present_callback_mock_;
  }

  fml::RefPtr<TestD3D12Context> d3d12_context() const { return d3d12_context_; }

 private:
  // |EmbedderTestContext|
  void SetSurface(DlISize surface_size) override;

  // |EmbedderTestContext|
  void SetupCompositor() override;

  // The device outlives the compositor and the surface, which hold textures
  // created on it.
  fml::RefPtr<TestD3D12Context> d3d12_context_;
  std::unique_ptr<TestD3D12Surface> surface_;
  DlISize surface_size_;
  size_t present_count_ = 0;
  ::testing::NiceMock<::testing::MockFunction<void()>> present_callback_mock_;

  FML_DISALLOW_COPY_AND_ASSIGN(EmbedderTestContextD3D12);
};

}  // namespace testing
}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_EMBEDDER_TESTS_EMBEDDER_TEST_CONTEXT_D3D12_H_
