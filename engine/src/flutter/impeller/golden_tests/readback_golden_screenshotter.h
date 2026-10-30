// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_GOLDEN_TESTS_READBACK_GOLDEN_SCREENSHOTTER_H_
#define FLUTTER_IMPELLER_GOLDEN_TESTS_READBACK_GOLDEN_SCREENSHOTTER_H_

#include <memory>

#include "flutter/impeller/golden_tests/golden_screenshotter.h"
#include "impeller/display_list/aiks_context.h"

namespace impeller {
namespace testing {

/// A golden screenshotter for any backend whose textures can be read back
/// through a blit pass, which covers every backend without a platform image
/// library of its own.
class ReadbackGoldenScreenshotter : public GoldenScreenshotter {
 public:
  explicit ReadbackGoldenScreenshotter(
      const std::unique_ptr<PlaygroundImpl>& playground);

  ~ReadbackGoldenScreenshotter() override;

  // |GoldenScreenshotter|
  std::unique_ptr<Screenshot> MakeScreenshot(
      const AiksContext& aiks_context,
      const std::shared_ptr<Texture>& texture) override;

  // |GoldenScreenshotter|
  PlaygroundImpl& GetPlayground() override;

 private:
  const std::unique_ptr<PlaygroundImpl>& playground_;
};

}  // namespace testing
}  // namespace impeller

#endif  // FLUTTER_IMPELLER_GOLDEN_TESTS_READBACK_GOLDEN_SCREENSHOTTER_H_
