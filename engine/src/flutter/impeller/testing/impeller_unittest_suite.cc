// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/impeller/testing/impeller_unittest_suite.h"

#include "flutter/fml/build_config.h"
#include "flutter/fml/logging.h"
#include "flutter/impeller/playground/playground_test.h"

#if FML_OS_WIN
#include "third_party/skia/include/codec/SkCodec.h"
#include "third_party/skia/include/codec/SkPngDecoder.h"
#endif  // FML_OS_WIN

namespace impeller {
namespace testing {

void ImpellerUnittestSetup() {
#if FML_OS_WIN
  // DirectWrite color emoji glyphs arrive as PNG and the font scaler asserts
  // without a registered decoder.
  SkCodecs::Register(SkPngDecoder::Decoder());
#endif  // FML_OS_WIN
  ::impeller::PlaygroundTest::SetupTestEnvironment();
}

}  // namespace testing
}  // namespace impeller
