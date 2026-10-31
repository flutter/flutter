// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_WINDOWS_TESTING_D3D12_MOCK_MANAGER_H_
#define FLUTTER_SHELL_PLATFORM_WINDOWS_TESTING_D3D12_MOCK_MANAGER_H_

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/windows/d3d12/manager.h"
#include "flutter/shell/platform/windows/d3d12/presenter.h"
#include "gmock/gmock.h"

namespace flutter {
namespace testing {
namespace d3d12 {

// A manager with no device. Only presenter creation can be stubbed.
class MockManager : public flutter::d3d12::Manager {
 public:
  MockManager() = default;

  MOCK_METHOD(std::unique_ptr<flutter::d3d12::Presenter>,
              CreatePresenter,
              (HWND, size_t, size_t),
              (override));

 private:
  FML_DISALLOW_COPY_AND_ASSIGN(MockManager);
};

}  // namespace d3d12
}  // namespace testing
}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_WINDOWS_TESTING_D3D12_MOCK_MANAGER_H_
