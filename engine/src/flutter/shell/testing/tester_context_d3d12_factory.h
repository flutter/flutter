// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_TESTING_TESTER_CONTEXT_D3D12_FACTORY_H_
#define FLUTTER_SHELL_TESTING_TESTER_CONTEXT_D3D12_FACTORY_H_

#include <memory>

#include "flutter/shell/testing/tester_context.h"

#define TESTER_ENABLE_D3D12 \
  (IMPELLER_SUPPORTS_RENDERING && IMPELLER_ENABLE_D3D12 && SHELL_ENABLE_D3D12)

namespace flutter {

class TesterContextD3D12Factory {
 public:
  /// Renders on the software adapter so test output does not depend on the
  /// installed GPU. `enable_validation` turns the debug layer on.
  static std::unique_ptr<TesterContext> Create(bool enable_validation);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_TESTING_TESTER_CONTEXT_D3D12_FACTORY_H_
