// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_WINDOWS_TESTING_D3D12_MOCK_PRESENTER_H_
#define FLUTTER_SHELL_PLATFORM_WINDOWS_TESTING_D3D12_MOCK_PRESENTER_H_

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/windows/d3d12/presenter.h"
#include "gmock/gmock.h"

namespace flutter {
namespace testing {
namespace d3d12 {

class MockPresenter : public flutter::d3d12::Presenter {
 public:
  MockPresenter() = default;

  MOCK_METHOD(bool, IsValid, (), (const, override));
  MOCK_METHOD(size_t, width, (), (const, override));
  MOCK_METHOD(size_t, height, (), (const, override));
  MOCK_METHOD(bool, Present, (ID3D12Resource*), (override));
  MOCK_METHOD(bool, Clear, (), (override));
  MOCK_METHOD(bool, Resize, (size_t, size_t), (override));
  MOCK_METHOD(void, SetVSyncEnabled, (bool), (override));
  MOCK_METHOD(bool, vsync_enabled, (), (const, override));

 private:
  FML_DISALLOW_COPY_AND_ASSIGN(MockPresenter);
};

}  // namespace d3d12
}  // namespace testing
}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_WINDOWS_TESTING_D3D12_MOCK_PRESENTER_H_
