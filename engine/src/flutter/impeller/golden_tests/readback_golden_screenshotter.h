// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_GOLDEN_TESTS_READBACK_GOLDEN_SCREENSHOTTER_H_
#define FLUTTER_IMPELLER_GOLDEN_TESTS_READBACK_GOLDEN_SCREENSHOTTER_H_

#include "flutter/impeller/golden_tests/golden_screenshotter.h"

namespace impeller {
namespace testing {

/// Converts textures rendered with a playground to screenshots by reading
/// them back with the generic `BlitPass` texture-to-buffer copy. Works with
/// any backend that supports that copy and doesn't depend on platform image
/// libraries.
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

  ReadbackGoldenScreenshotter(const ReadbackGoldenScreenshotter&) = delete;

  ReadbackGoldenScreenshotter& operator=(const ReadbackGoldenScreenshotter&) =
      delete;
};

}  // namespace testing
}  // namespace impeller

#endif  // FLUTTER_IMPELLER_GOLDEN_TESTS_READBACK_GOLDEN_SCREENSHOTTER_H_
