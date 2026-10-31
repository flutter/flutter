// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/embedder/tests/embedder_test.h"
#include "flutter/shell/platform/embedder/tests/embedder_test_context_d3d12.h"

namespace flutter::testing {

EmbedderTestContext& EmbedderTest::GetD3D12Context() {
  if (!d3d12_context_) {
    d3d12_context_ =
        std::make_unique<EmbedderTestContextD3D12>(GetFixturesDirectory());
  }
  return *d3d12_context_.get();
}

}  // namespace flutter::testing
