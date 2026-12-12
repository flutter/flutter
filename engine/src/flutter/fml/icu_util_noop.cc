// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/fml/icu_util.h"

// Built when ICU is not linked (skia_use_apple_unicode): there is no ICU
// data to load, so any icudtl.dat path or mapping the embedder passes is
// ignored

namespace fml {
namespace icu {

void InitializeICU(const std::string& icu_data_path) {}

void InitializeICUFromMapping(std::unique_ptr<Mapping> mapping) {}

}  // namespace icu
}  // namespace fml
