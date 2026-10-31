// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/windows/d3d12/presenter.h"

#include "flutter/shell/platform/windows/d3d12/manager.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

namespace {

// A plain top level window, never shown.
class TestWindow {
 public:
  TestWindow() {
    static const wchar_t* kClassName = L"FlutterD3D12PresenterTestWindow";
    static bool registered = false;
    if (!registered) {
      WNDCLASSEXW window_class = {};
      window_class.cbSize = sizeof(window_class);
      window_class.lpfnWndProc = ::DefWindowProcW;
      window_class.hInstance = ::GetModuleHandleW(nullptr);
      window_class.lpszClassName = kClassName;
      ::RegisterClassExW(&window_class);
      registered = true;
    }
    hwnd_ = ::CreateWindowExW(0, kClassName, L"", WS_OVERLAPPEDWINDOW, 0, 0,
                              320, 240, nullptr, nullptr,
                              ::GetModuleHandleW(nullptr), nullptr);
  }

  ~TestWindow() {
    if (hwnd_) {
      ::DestroyWindow(hwnd_);
    }
  }

  HWND hwnd() const { return hwnd_; }

 private:
  HWND hwnd_ = nullptr;
};

}  // namespace

TEST(D3D12PresenterTest, PresentsClearsAndResizes) {
  auto manager = d3d12::Manager::Create(d3d12::GpuPreference::NoPreference,
                                        /*use_warp=*/true,
                                        /*enable_debug_layer=*/false);
  ASSERT_NE(manager, nullptr);
  TestWindow window;
  ASSERT_NE(window.hwnd(), nullptr);

  auto presenter = manager->CreatePresenter(window.hwnd(), 320u, 240u);
  if (!presenter) {
    GTEST_SKIP() << "DirectComposition is not available here.";
  }
  EXPECT_TRUE(presenter->IsValid());
  EXPECT_EQ(presenter->width(), 320u);
  EXPECT_EQ(presenter->height(), 240u);
  EXPECT_TRUE(presenter->vsync_enabled());

  auto frame = manager->CreateTexture(320u, 240u, DXGI_FORMAT_B8G8R8A8_UNORM,
                                      /*render_target=*/true);
  ASSERT_NE(frame, nullptr);
  EXPECT_TRUE(presenter->Present(frame.Get()));
  EXPECT_TRUE(presenter->Clear());

  // Presenting without waiting for the vertical blank works too.
  presenter->SetVSyncEnabled(false);
  EXPECT_FALSE(presenter->vsync_enabled());
  EXPECT_TRUE(presenter->Present(frame.Get()));

  EXPECT_TRUE(presenter->Resize(160u, 120u));
  EXPECT_EQ(presenter->width(), 160u);
  EXPECT_EQ(presenter->height(), 120u);
  // A frame of the old size no longer fits the buffers.
  EXPECT_FALSE(presenter->Present(frame.Get()));

  auto small_frame =
      manager->CreateTexture(160u, 120u, DXGI_FORMAT_B8G8R8A8_UNORM,
                             /*render_target=*/true);
  ASSERT_NE(small_frame, nullptr);
  EXPECT_TRUE(presenter->Present(small_frame.Get()));
  // Resizing to the same size is a no-op.
  EXPECT_TRUE(presenter->Resize(160u, 120u));
  EXPECT_TRUE(presenter->Present(small_frame.Get()));
}

TEST(D3D12PresenterTest, NeedsAWindow) {
  auto manager = d3d12::Manager::Create(d3d12::GpuPreference::NoPreference,
                                        /*use_warp=*/true,
                                        /*enable_debug_layer=*/false);
  ASSERT_NE(manager, nullptr);
  EXPECT_EQ(manager->CreatePresenter(nullptr, 320u, 240u), nullptr);
}

}  // namespace testing
}  // namespace flutter
