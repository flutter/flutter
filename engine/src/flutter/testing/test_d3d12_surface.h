// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_TESTING_TEST_D3D12_SURFACE_H_
#define FLUTTER_TESTING_TEST_D3D12_SURFACE_H_

#include <memory>

#include "flutter/display_list/geometry/dl_geometry_types.h"
#include "flutter/fml/macros.h"
#include "flutter/testing/test_d3d12_context.h"
#include "third_party/skia/include/core/SkImage.h"

namespace flutter::testing {

/// A texture the engine renders into, readable as a raster image.
class TestD3D12Surface {
 public:
  static std::unique_ptr<TestD3D12Surface> Create(
      fml::RefPtr<TestD3D12Context> context,
      const DlISize& surface_size);

  ~TestD3D12Surface();

  bool IsValid() const;

  ID3D12Resource* GetTexture() const;

  DXGI_FORMAT GetFormat() const;

  sk_sp<SkImage> GetSurfaceSnapshot();

 private:
  fml::RefPtr<TestD3D12Context> context_;
  Microsoft::WRL::ComPtr<ID3D12Resource> texture_;

  TestD3D12Surface(fml::RefPtr<TestD3D12Context> context,
                   Microsoft::WRL::ComPtr<ID3D12Resource> texture);

  FML_DISALLOW_COPY_AND_ASSIGN(TestD3D12Surface);
};

}  // namespace flutter::testing

#endif  // FLUTTER_TESTING_TEST_D3D12_SURFACE_H_
