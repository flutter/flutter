// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/impeller/golden_tests/readback_golden_screenshotter.h"

#include "flutter/fml/logging.h"
#include "flutter/impeller/testing/readback_screenshotter.h"

namespace impeller {
namespace testing {

ReadbackGoldenScreenshotter::ReadbackGoldenScreenshotter(
    const std::unique_ptr<PlaygroundImpl>& playground)
    : playground_(playground) {
  FML_CHECK(playground_);
}

ReadbackGoldenScreenshotter::~ReadbackGoldenScreenshotter() = default;

std::unique_ptr<Screenshot> ReadbackGoldenScreenshotter::MakeScreenshot(
    const AiksContext& aiks_context,
    const std::shared_ptr<Texture>& texture) {
  return ReadbackScreenshotter::MakeScreenshot(aiks_context.GetContext(),
                                               texture);
}

PlaygroundImpl& ReadbackGoldenScreenshotter::GetPlayground() {
  return *playground_;
}

}  // namespace testing
}  // namespace impeller
