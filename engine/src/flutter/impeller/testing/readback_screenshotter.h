// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_TESTING_READBACK_SCREENSHOTTER_H_
#define FLUTTER_IMPELLER_TESTING_READBACK_SCREENSHOTTER_H_

#include <memory>

#include "flutter/impeller/testing/screenshot.h"
#include "impeller/renderer/context.h"

namespace impeller {
namespace testing {

/// Reads a texture back through a blit pass into a host visible buffer. Only
/// the rendering API neutral parts of the context are used, so this works for
/// any backend whose blit pass can copy a texture into a buffer.
class ReadbackScreenshotter {
 public:
  static std::unique_ptr<Screenshot> MakeScreenshot(
      const std::shared_ptr<Context>& context,
      const std::shared_ptr<Texture>& texture);
};

}  // namespace testing
}  // namespace impeller

#endif  // FLUTTER_IMPELLER_TESTING_READBACK_SCREENSHOTTER_H_
