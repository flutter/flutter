// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.
#include "flutter/fml/macros.h"
#include "flutter/shell/platform/windows/flutter_window.h"
#include "flutter/shell/platform/windows/testing/flutter_windows_engine_builder.h"
#include "flutter/shell/platform/windows/testing/mock_window_binding_handler_delegate.h"
#include "flutter/shell/platform/windows/testing/mock_windows_proc_table.h"
#include "flutter/shell/platform/windows/testing/windows_test.h"
#include "flutter/shell/platform/windows/testing/wm_builders.h"

#include "gmock/gmock.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

using ::testing::_;
using ::testing::AnyNumber;
using ::testing::Eq;
using ::testing::Invoke;
using ::testing::Return;

namespace {
static constexpr int32_t kDefaultPointerDeviceId = 0;

class MockFlutterWindow : public FlutterWindow {
 public:
  explicit MockFlutterWindow(bool reset_view_on_exit = true)
      : reset_view_on_exit_(reset_view_on_exit) {
    ON_CALL(*this, GetDpiScale())
        .WillByDefault(Return(this->FlutterWindow::GetDpiScale()));
  }

  // Used for injecting a proc_table to override calls to the windows API
  MockFlutterWindow(int width,
                    int height,
                    std::shared_ptr<WindowsProcTable> proc_table = nullptr)
      : FlutterWindow(width, height, nullptr, std::move(proc_table)) {}

  virtual ~MockFlutterWindow() {
    if (reset_view_on_exit_) {
      SetView(nullptr);
    }
  }

  // Wrapper for GetCurrentDPI() which is a protected method.
  UINT GetDpi() { return GetCurrentDPI(); }
  // Simulates a WindowProc message from the OS.
  LRESULT InjectWindowMessage(UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) {
    return HandleMessage(message, wparam, lparam);
  }

  MOCK_METHOD(void, OnDpiScale, (unsigned int), (override));
  MOCK_METHOD(void, OnResize, (unsigned int, unsigned int), (override));
  MOCK_METHOD(float, GetScrollOffsetMultiplier, (), (override));
  MOCK_METHOD(float, GetDpiScale, (), (override));
  MOCK_METHOD(void, UpdateCursorRect, (const Rect&), (override));
  MOCK_METHOD(void, OnResetImeComposing, (), (override));
  MOCK_METHOD(UINT, Win32DispatchMessage, (UINT, WPARAM, LPARAM), (override));
  MOCK_METHOD(BOOL, Win32PeekMessage, (LPMSG, UINT, UINT, UINT), (override));
  MOCK_METHOD(uint32_t, Win32MapVkToChar, (uint32_t), (override));
  MOCK_METHOD(HWND, GetWindowHandle, (), (override));
  MOCK_METHOD(ui::AXFragmentRootDelegateWin*,
              GetAxFragmentRootDelegate,
              (),
              (override));
  MOCK_METHOD(void, OnWindowStateEvent, (WindowStateEvent), (override));

 protected:
  // |KeyboardManager::WindowDelegate|
  LRESULT Win32DefWindowProc(HWND hWnd,
                             UINT Msg,
                             WPARAM wParam,
                             LPARAM lParam) override {
    return kWmResultDefault;
  }

 private:
  bool reset_view_on_exit_;
  FML_DISALLOW_COPY_AND_ASSIGN(MockFlutterWindow);
};

LRESULT InjectPointerMessageWithClientPoint(MockFlutterWindow& window,
                                            UINT message,
                                            WPARAM wparam,
                                            int x,
                                            int y) {
  HWND flutter_window = window.FlutterWindow::GetWindowHandle();
  HWND parent_window =
      CreateWindowEx(0, L"STATIC", L"", WS_POPUP, 100, 100, 300, 300, nullptr,
                     nullptr, GetModuleHandle(nullptr), nullptr);
  EXPECT_NE(parent_window, nullptr);
  EXPECT_NE(SetParent(flutter_window, parent_window), nullptr);
  EXPECT_TRUE(SetWindowPos(flutter_window, nullptr, 0, 0, 100, 100,
                           SWP_NOZORDER | SWP_NOACTIVATE));

  POINT point = {x, y};
  EXPECT_TRUE(ClientToScreen(flutter_window, &point));
  LRESULT result =
      window.InjectWindowMessage(message, wparam, MAKELPARAM(point.x, point.y));

  EXPECT_NE(SetParent(flutter_window, HWND_MESSAGE), nullptr);
  DestroyWindow(parent_window);
  return result;
}

class MockFlutterWindowsView : public FlutterWindowsView {
 public:
  MockFlutterWindowsView(FlutterWindowsEngine* engine,
                         std::unique_ptr<WindowBindingHandler> window_binding)
      : FlutterWindowsView(kImplicitViewId,
                           engine,
                           std::move(window_binding),
                           false,
                           BoxConstraints()) {}
  ~MockFlutterWindowsView() {}

  MOCK_METHOD(void,
              NotifyWinEventWrapper,
              (ui::AXPlatformNodeWin*, ax::mojom::Event),
              (override));

 private:
  FML_DISALLOW_COPY_AND_ASSIGN(MockFlutterWindowsView);
};

class FlutterWindowTest : public WindowsTest {};

}  // namespace

TEST_F(FlutterWindowTest, CreateDestroy) {
  std::unique_ptr<FlutterWindowsEngine> engine =
      FlutterWindowsEngineBuilder{GetContext()}.Build();
  FlutterWindow window(800, 600, engine->display_manager());
  ASSERT_TRUE(TRUE);
}

TEST_F(FlutterWindowTest, OnBitmapSurfaceUpdated) {
  std::unique_ptr<FlutterWindowsEngine> engine =
      FlutterWindowsEngineBuilder{GetContext()}.Build();
  FlutterWindow win32window(100, 100, engine->display_manager());
  int old_handle_count = GetGuiResources(GetCurrentProcess(), GR_GDIOBJECTS);

  constexpr size_t row_bytes = 100 * 4;
  constexpr size_t height = 100;
  std::array<char, row_bytes * height> allocation;
  win32window.OnBitmapSurfaceUpdated(allocation.data(), row_bytes, height);

  int new_handle_count = GetGuiResources(GetCurrentProcess(), GR_GDIOBJECTS);
  // Check GDI resources leak
  EXPECT_EQ(old_handle_count, new_handle_count);
}

// Tests that composing rect updates are transformed from Flutter logical
// coordinates to device coordinates and passed to the text input manager
// when the DPI scale is 100% (96 DPI).
TEST_F(FlutterWindowTest, OnCursorRectUpdatedRegularDPI) {
  MockFlutterWindow win32window;
  EXPECT_CALL(win32window, GetDpiScale()).WillOnce(Return(1.0));

  Rect cursor_rect(Point(10, 20), Size(30, 40));
  EXPECT_CALL(win32window, UpdateCursorRect(cursor_rect)).Times(1);

  win32window.OnCursorRectUpdated(cursor_rect);
}

// Tests that composing rect updates are transformed from Flutter logical
// coordinates to device coordinates and passed to the text input manager
// when the DPI scale is 150% (144 DPI).
TEST_F(FlutterWindowTest, OnCursorRectUpdatedHighDPI) {
  MockFlutterWindow win32window;
  EXPECT_CALL(win32window, GetDpiScale()).WillOnce(Return(1.5));

  Rect expected_cursor_rect(Point(15, 30), Size(45, 60));
  EXPECT_CALL(win32window, UpdateCursorRect(expected_cursor_rect)).Times(1);

  Rect cursor_rect(Point(10, 20), Size(30, 40));
  win32window.OnCursorRectUpdated(cursor_rect);
}

TEST_F(FlutterWindowTest, OnPointerStarSendsDeviceType) {
  std::unique_ptr<FlutterWindowsEngine> engine =
      FlutterWindowsEngineBuilder{GetContext()}.Build();
  FlutterWindow win32window(100, 100, engine->display_manager());
  MockWindowBindingHandlerDelegate delegate;
  EXPECT_CALL(delegate, OnWindowStateEvent).Times(AnyNumber());
  win32window.SetView(&delegate);

  // Move
  EXPECT_CALL(delegate,
              OnPointerMove(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                            kDefaultPointerDeviceId, 0, 0, 0, 0))
      .Times(1);
  EXPECT_CALL(delegate,
              OnPointerMove(10.0, 10.0, kFlutterPointerDeviceKindTouch,
                            kDefaultPointerDeviceId, 0, 0, 0, 0))
      .Times(1);
  EXPECT_CALL(delegate,
              OnPointerMove(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId, 0, 0, 0, 0))
      .Times(1);

  // Down
  EXPECT_CALL(delegate,
              OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonMousePrimary, 0, 0))
      .Times(1);
  EXPECT_CALL(delegate,
              OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindTouch,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonMousePrimary, 0, 0))
      .Times(1);
  EXPECT_CALL(delegate,
              OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonMousePrimary, 0, 0))
      .Times(1);

  // Up
  EXPECT_CALL(delegate, OnPointerUp(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                                    kDefaultPointerDeviceId,
                                    kFlutterPointerButtonMousePrimary))
      .Times(1);
  EXPECT_CALL(delegate, OnPointerUp(10.0, 10.0, kFlutterPointerDeviceKindTouch,
                                    kDefaultPointerDeviceId,
                                    kFlutterPointerButtonMousePrimary))
      .Times(1);
  EXPECT_CALL(delegate, OnPointerUp(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                                    kDefaultPointerDeviceId,
                                    kFlutterPointerButtonMousePrimary))
      .Times(1);

  // Leave
  EXPECT_CALL(delegate,
              OnPointerLeave(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                             kDefaultPointerDeviceId))
      .Times(1);
  EXPECT_CALL(delegate,
              OnPointerLeave(10.0, 10.0, kFlutterPointerDeviceKindTouch,
                             kDefaultPointerDeviceId))
      .Times(1);
  EXPECT_CALL(delegate,
              OnPointerLeave(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                             kDefaultPointerDeviceId))
      .Times(1);

  win32window.OnPointerMove(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                            kDefaultPointerDeviceId, 0, 0, 0, 0);
  win32window.OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonMousePrimary, 0, 0);
  win32window.OnPointerUp(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                          kDefaultPointerDeviceId,
                          kFlutterPointerButtonMousePrimary);
  win32window.OnPointerLeave(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                             kDefaultPointerDeviceId);

  // Touch
  win32window.OnPointerMove(10.0, 10.0, kFlutterPointerDeviceKindTouch,
                            kDefaultPointerDeviceId, 0, 0, 0, 0);
  win32window.OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindTouch,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonMousePrimary, 0, 0);
  win32window.OnPointerUp(10.0, 10.0, kFlutterPointerDeviceKindTouch,
                          kDefaultPointerDeviceId,
                          kFlutterPointerButtonMousePrimary);
  win32window.OnPointerLeave(10.0, 10.0, kFlutterPointerDeviceKindTouch,
                             kDefaultPointerDeviceId);

  // Pen
  win32window.OnPointerMove(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId, 0, 0, 0, 0);
  win32window.OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonMousePrimary, 0, 0);
  win32window.OnPointerUp(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                          kDefaultPointerDeviceId,
                          kFlutterPointerButtonMousePrimary);
  win32window.OnPointerLeave(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                             kDefaultPointerDeviceId);

  // Destruction of win32window sends a HIDE update. In situ, the window is
  // owned by the delegate, and so is destructed first. Not so here.
  win32window.SetView(nullptr);
}

TEST_F(FlutterWindowTest, OnStylusPointerDown) {
  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  // Set up expectations for the mock
  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_INCONTACT;
        }
        return TRUE;
      });

  EXPECT_CALL(*mock_proc_table, GetPointerPenInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_PEN_INFO* pen_info) {
        if (pen_info != nullptr) {
          pen_info->pressure = 720;  // Non-zero pressure for contact events
          pen_info->rotation = 10;
          pen_info->penFlags = 0;
        }
        return TRUE;
      });

  POINTER_INFO test_pointer_info = {};
  BOOL result = mock_proc_table->GetPointerInfo(1, &test_pointer_info);

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;

  win32window.SetView(&delegate);

  EXPECT_CALL(delegate,
              OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonStylusContact, 10, 720))
      .Times(1);

  UINT32 pointerId = 1;
  WPARAM wparam = static_cast<WPARAM>(pointerId);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERDOWN, wparam, 10,
                                      10);
}

TEST_F(FlutterWindowTest, OnStylusPointerMove) {
  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  EXPECT_CALL(*mock_proc_table, GetPointerPenInfoHistory(_, _, _)).Times(0);
  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerId = pointer_id;
          pointer_info->historyCount = 1;
          pointer_info->pointerFlags =
              POINTER_FLAG_INCONTACT | POINTER_FLAG_UPDATE;
        }
        return TRUE;
      });

  EXPECT_CALL(*mock_proc_table, GetPointerPenInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_PEN_INFO* pen_info) {
        if (pen_info != nullptr) {
          pen_info->pressure = 720;  // Non-zero pressure for contact events
          pen_info->rotation = 10;   // This is PRE-transformation to radians.
          pen_info->penFlags = 0;
        }
        return TRUE;
      });

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;
  win32window.SetView(&delegate);

  EXPECT_CALL(delegate,
              OnPointerMove(15, 20, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonStylusContact, 10, 720, 0))
      .Times(1);

  UINT32 pointerId = 1;
  WPARAM wparam = static_cast<WPARAM>(pointerId);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERUPDATE, wparam, 15,
                                      20);
}

TEST_F(FlutterWindowTest, CoalescedPenMovesPreserveOrderAndPenData) {
  auto table = std::make_shared<MockWindowsProcTable>();
  MockFlutterWindow window(100, 100, table);
  MockWindowBindingHandlerDelegate delegate;
  window.SetView(&delegate);

  EXPECT_CALL(*table, GetPointerInfo(7, _))
      .WillOnce([](UINT32 id, POINTER_INFO* info) {
        info->pointerId = id;
        info->pointerType = PT_PEN;
        info->pointerFlags = POINTER_FLAG_INCONTACT | POINTER_FLAG_UPDATE;
        info->historyCount = 3;
        return TRUE;
      });
  EXPECT_CALL(*table, GetPointerPenInfo(7, _))
      .WillOnce([](UINT32, POINTER_PEN_INFO* pen) {
        pen->pressure = 768;
        pen->rotation = 30;
        pen->penFlags = PEN_FLAG_NONE;
        return TRUE;
      });
  EXPECT_CALL(*table, GetPointerPenInfoHistory(7, _, _))
      .WillOnce([&window](UINT32, UINT32* count, POINTER_PEN_INFO* history) {
        EXPECT_EQ(*count, 3u);
        // InjectPointerMessageWithClientPoint offsets the window on screen.
        HWND hwnd = window.FlutterWindow::GetWindowHandle();
        for (UINT32 i = 0; i < *count; ++i) {
          auto& pen = history[i];
          pen.pointerInfo.pointerFlags =
              POINTER_FLAG_INCONTACT | POINTER_FLAG_UPDATE;
          POINT point = {10 - 5 * static_cast<LONG>(i), i == 1 ? 9 : 0};
          EXPECT_TRUE(ClientToScreen(hwnd, &point));
          pen.pointerInfo.ptPixelLocation = point;
          pen.pressure = (3 - i) * 256;
          pen.rotation = (3 - i) * 10;
          pen.penFlags = i == 1 ? PEN_FLAG_BARREL : PEN_FLAG_NONE;
        }
        return TRUE;
      });

  ::testing::InSequence sequence;
  constexpr auto contact = kFlutterPointerButtonStylusContact;
  EXPECT_CALL(delegate, OnPointerMove(0, 0, kFlutterPointerDeviceKindStylus, 0,
                                      contact, 10, 256, 0));
  EXPECT_CALL(
      delegate,
      OnPointerMove(5, 9, kFlutterPointerDeviceKindStylus, 0,
                    contact | kFlutterPointerButtonStylusPrimary, 20, 512, 0));
  EXPECT_CALL(delegate, OnPointerMove(10, 0, kFlutterPointerDeviceKindStylus, 0,
                                      contact, 30, 768, 0));
  InjectPointerMessageWithClientPoint(window, WM_POINTERUPDATE, 7, 10, 0);
}

TEST_F(FlutterWindowTest, PenHistoryFailureStillSendsCurrentMove) {
  auto table = std::make_shared<MockWindowsProcTable>();
  MockFlutterWindow window(100, 100, table);
  MockWindowBindingHandlerDelegate delegate;
  window.SetView(&delegate);
  EXPECT_CALL(*table, GetPointerInfo(7, _))
      .WillOnce([](UINT32 id, POINTER_INFO* info) {
        info->pointerId = id;
        info->pointerType = PT_PEN;
        info->pointerFlags = POINTER_FLAG_INCONTACT | POINTER_FLAG_UPDATE;
        info->historyCount = 3;
        return TRUE;
      });
  EXPECT_CALL(*table, GetPointerPenInfo(7, _))
      .WillOnce([](UINT32, POINTER_PEN_INFO* pen) {
        pen->pressure = 768;
        pen->rotation = 30;
        pen->penFlags = PEN_FLAG_NONE;
        return TRUE;
      });
  EXPECT_CALL(*table, GetPointerPenInfoHistory(7, _, _))
      .WillOnce(Return(FALSE));
  EXPECT_CALL(delegate,
              OnPointerMove(10, 0, kFlutterPointerDeviceKindStylus, 0,
                            kFlutterPointerButtonStylusContact, 30, 768, 0));
  InjectPointerMessageWithClientPoint(window, WM_POINTERUPDATE, 7, 10, 0);
}

TEST_F(FlutterWindowTest, OnStylusPointerUp) {
  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillOnce([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_INCONTACT;
        }
        return TRUE;
      })
      .WillOnce([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_UP;
        }
        return TRUE;
      });

  EXPECT_CALL(*mock_proc_table, GetPointerPenInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_PEN_INFO* pen_info) {
        if (pen_info != nullptr) {
          pen_info->pressure = 720;
          pen_info->rotation = 0;
          pen_info->penFlags = 0;
        }
        return TRUE;
      });

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;
  win32window.SetView(&delegate);

  EXPECT_CALL(delegate,
              OnPointerDown(25, 30, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonStylusContact, 0, 720))
      .Times(1);
  EXPECT_CALL(delegate, OnPointerUp(25, 30, kFlutterPointerDeviceKindStylus,
                                    kDefaultPointerDeviceId, 0))
      .Times(1);

  UINT32 pointerId = 1;
  WPARAM wparam = static_cast<WPARAM>(pointerId);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERDOWN, wparam, 25,
                                      30);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERUP, wparam, 25,
                                      30);
}

TEST_F(FlutterWindowTest, OnStylusPointerLeave) {
  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_UP;
        }
        return TRUE;
      });

  EXPECT_CALL(*mock_proc_table, GetPointerPenInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_PEN_INFO* pen_info) {
        if (pen_info != nullptr) {
          pen_info->pressure = 720;
          pen_info->rotation = 0;
          pen_info->penFlags = 0;
        }
        return TRUE;
      });

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;
  win32window.SetView(&delegate);

  EXPECT_CALL(delegate, OnPointerLeave(35, 40, kFlutterPointerDeviceKindStylus,
                                       kDefaultPointerDeviceId))
      .Times(1);

  UINT32 pointerId = 1;
  WPARAM wparam = static_cast<WPARAM>(pointerId);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERLEAVE, wparam, 35,
                                      40);
}

TEST_F(FlutterWindowTest, OnStylusPointerHover) {
  // Test that WM_POINTERUPDATE without POINTER_FLAG_INCONTACT (hover) is
  // handled
  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  EXPECT_CALL(*mock_proc_table, GetPointerPenInfoHistory(_, _, _)).Times(0);
  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillOnce([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerId = 1;
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerFlags = POINTER_FLAG_INCONTACT;
          pointer_info->ptPixelLocation.x = 45;
          pointer_info->ptPixelLocation.y = 50;
        }
        return TRUE;
      })
      .WillOnce([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerId = 1;
          pointer_info->pointerType = PT_PEN;
          // No POINTER_FLAG_INCONTACT - this simulates a hover event
          pointer_info->pointerFlags = POINTER_FLAG_UPDATE;
          pointer_info->historyCount = 3;
          pointer_info->ptPixelLocation.x = 45;
          pointer_info->ptPixelLocation.y = 50;
        }
        return TRUE;
      });

  EXPECT_CALL(*mock_proc_table, GetPointerPenInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_PEN_INFO* pen_info) {
        if (pen_info != nullptr) {
          pen_info->pressure = 0;
          pen_info->rotation = 0;
          pen_info->penFlags = 0;
        }
        return TRUE;
      });

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;
  win32window.SetView(&delegate);

  // First establish the pointer with WM_POINTERDOWN
  EXPECT_CALL(delegate,
              OnPointerDown(45, 50, kFlutterPointerDeviceKindStylus, 0,
                            kFlutterPointerButtonStylusContact, 0, 0))
      .Times(1);

  UINT32 pointerId = 1;
  WPARAM wparam = static_cast<WPARAM>(pointerId);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERDOWN, wparam, 45,
                                      50);

  // Now expect OnPointerMove to be called for hover events
  EXPECT_CALL(delegate, OnPointerMove(45, 50, kFlutterPointerDeviceKindStylus,
                                      0, 0, 0, 0, 0))
      .Times(1);

  // Inject WM_POINTERUPDATE message (hover event)
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERUPDATE, wparam, 45,
                                      50);
}

TEST_F(FlutterWindowTest, OnStylusHoverAfterPointerUp) {
  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillOnce([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_INCONTACT;
        }
        return TRUE;
      })
      .WillOnce([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_UP;
        }
        return TRUE;
      })
      .WillOnce([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_UPDATE;
        }
        return TRUE;
      });

  EXPECT_CALL(*mock_proc_table, GetPointerPenInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_PEN_INFO* pen_info) {
        if (pen_info != nullptr) {
          pen_info->pressure = 720;
          pen_info->rotation = 0;
          pen_info->penFlags = 0;
        }
        return TRUE;
      });

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;
  win32window.SetView(&delegate);

  EXPECT_CALL(delegate,
              OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonStylusContact, 0, 720))
      .Times(1);
  EXPECT_CALL(delegate, OnPointerUp(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                                    kDefaultPointerDeviceId, 0))
      .Times(1);
  EXPECT_CALL(delegate,
              OnPointerMove(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId, 0, 0, 720, 0))
      .Times(1);

  UINT32 pointerId = 1;
  WPARAM wparam = static_cast<WPARAM>(pointerId);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERDOWN, wparam, 10,
                                      10);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERUP, wparam, 10,
                                      10);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERUPDATE, wparam, 10,
                                      10);
}

TEST_F(FlutterWindowTest, OnStylusBarrelButtonUsesPenFlags) {
  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_INCONTACT;
        }
        return TRUE;
      });

  EXPECT_CALL(*mock_proc_table, GetPointerPenInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_PEN_INFO* pen_info) {
        if (pen_info != nullptr) {
          pen_info->pressure = 720;
          pen_info->rotation = 0;
          pen_info->penFlags = PEN_FLAG_BARREL;
        }
        return TRUE;
      });

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;
  win32window.SetView(&delegate);

  EXPECT_CALL(delegate,
              OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonStylusContact |
                                kFlutterPointerButtonStylusPrimary,
                            0, 720))
      .Times(1);

  UINT32 pointerId = 1;
  WPARAM wparam = static_cast<WPARAM>(pointerId);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERDOWN, wparam, 10,
                                      10);
}

TEST_F(FlutterWindowTest, OnStylusEraserButtonUsesPenFlags) {
  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_INCONTACT;
        }
        return TRUE;
      });

  EXPECT_CALL(*mock_proc_table, GetPointerPenInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_PEN_INFO* pen_info) {
        if (pen_info != nullptr) {
          pen_info->pressure = 720;
          pen_info->rotation = 0;
          pen_info->penFlags = PEN_FLAG_ERASER;
        }
        return TRUE;
      });

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;
  win32window.SetView(&delegate);

  EXPECT_CALL(delegate,
              OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonStylusContact |
                                kFlutterPointerButtonStylusSecondary,
                            0, 720))
      .Times(1);

  UINT32 pointerId = 1;
  WPARAM wparam = static_cast<WPARAM>(pointerId);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERDOWN, wparam, 10,
                                      10);
}

TEST_F(FlutterWindowTest, OnInvertedStylusPointerDownUsesDeviceKind) {
  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_INCONTACT;
        }
        return TRUE;
      });

  EXPECT_CALL(*mock_proc_table, GetPointerPenInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_PEN_INFO* pen_info) {
        if (pen_info != nullptr) {
          pen_info->pressure = 720;
          pen_info->rotation = 0;
          pen_info->penFlags = PEN_FLAG_INVERTED;
        }
        return TRUE;
      });

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;
  win32window.SetView(&delegate);

  EXPECT_CALL(delegate,
              OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindInvertedStylus,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonStylusContact, 0, 720))
      .Times(1);

  UINT32 pointerId = 1;
  WPARAM wparam = static_cast<WPARAM>(pointerId);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERDOWN, wparam, 10,
                                      10);
}

TEST_F(FlutterWindowTest, OnStylusBarrelButtonUpdateMovesWithUpdatedButtons) {
  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_INCONTACT;
        }
        return TRUE;
      });

  EXPECT_CALL(*mock_proc_table, GetPointerPenInfo(_, _))
      .WillOnce([](UINT32 pointer_id, POINTER_PEN_INFO* pen_info) {
        if (pen_info != nullptr) {
          pen_info->pressure = 720;
          pen_info->rotation = 0;
          pen_info->penFlags = 0;
        }
        return TRUE;
      })
      .WillOnce([](UINT32 pointer_id, POINTER_PEN_INFO* pen_info) {
        if (pen_info != nullptr) {
          pen_info->pressure = 720;
          pen_info->rotation = 0;
          pen_info->penFlags = PEN_FLAG_BARREL;
        }
        return TRUE;
      });

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;
  win32window.SetView(&delegate);

  EXPECT_CALL(delegate,
              OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonStylusContact, 0, 720))
      .Times(1);
  EXPECT_CALL(delegate,
              OnPointerMove(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonStylusContact |
                                kFlutterPointerButtonStylusPrimary,
                            0, 720, 0))
      .Times(1);

  UINT32 pointerId = 1;
  WPARAM wparam = static_cast<WPARAM>(pointerId);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERDOWN, wparam, 10,
                                      10);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERUPDATE, wparam, 10,
                                      10);
}

TEST_F(FlutterWindowTest, OnStylusBarrelButtonUpdateMovesWithReleasedButton) {
  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_PEN;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_INCONTACT;
        }
        return TRUE;
      });

  EXPECT_CALL(*mock_proc_table, GetPointerPenInfo(_, _))
      .WillOnce([](UINT32 pointer_id, POINTER_PEN_INFO* pen_info) {
        if (pen_info != nullptr) {
          pen_info->pressure = 720;
          pen_info->rotation = 0;
          pen_info->penFlags = PEN_FLAG_BARREL;
        }
        return TRUE;
      })
      .WillOnce([](UINT32 pointer_id, POINTER_PEN_INFO* pen_info) {
        if (pen_info != nullptr) {
          pen_info->pressure = 720;
          pen_info->rotation = 0;
          pen_info->penFlags = 0;
        }
        return TRUE;
      });

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;
  win32window.SetView(&delegate);

  EXPECT_CALL(delegate,
              OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonStylusContact |
                                kFlutterPointerButtonStylusPrimary,
                            0, 720))
      .Times(1);
  EXPECT_CALL(delegate,
              OnPointerMove(10.0, 10.0, kFlutterPointerDeviceKindStylus,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonStylusContact, 0, 720, 0))
      .Times(1);

  UINT32 pointerId = 1;
  WPARAM wparam = static_cast<WPARAM>(pointerId);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERDOWN, wparam, 10,
                                      10);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERUPDATE, wparam, 10,
                                      10);
}

TEST_F(FlutterWindowTest, OnMousePointerDown) {
  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_MOUSE;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_INCONTACT |
                                       POINTER_FLAG_FIRSTBUTTON |
                                       POINTER_FLAG_DOWN;
        }
        return TRUE;
      });

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;
  win32window.SetView(&delegate);

  EXPECT_CALL(delegate, OnPointerDown(45, 50, kFlutterPointerDeviceKindMouse,
                                      kDefaultPointerDeviceId,
                                      kFlutterPointerButtonMousePrimary, 0, 0))
      .Times(1);

  UINT32 pointerId = 1;
  WPARAM wparam = static_cast<WPARAM>(pointerId);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERDOWN, wparam, 45,
                                      50);
}

TEST_F(FlutterWindowTest, NonPrimaryMouseButtonCapturesPointer) {
  MockFlutterWindow win32window(100, 100);
  MockWindowBindingHandlerDelegate delegate;
  EXPECT_CALL(win32window, OnWindowStateEvent).Times(AnyNumber());
  EXPECT_CALL(delegate, OnWindowStateEvent).Times(AnyNumber());
  win32window.SetView(&delegate);

  HWND window_handle = win32window.FlutterWindow::GetWindowHandle();
  ASSERT_NE(window_handle, nullptr);
  ReleaseCapture();
  ASSERT_EQ(GetCapture(), nullptr);

  EXPECT_CALL(delegate,
              OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonMouseSecondary, 0, 0))
      .Times(1);
  win32window.InjectWindowMessage(WM_RBUTTONDOWN, MK_RBUTTON,
                                  MAKELPARAM(10, 10));
  EXPECT_EQ(GetCapture(), window_handle);

  EXPECT_CALL(delegate, OnPointerUp(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                                    kDefaultPointerDeviceId,
                                    kFlutterPointerButtonMouseSecondary))
      .Times(1);
  win32window.InjectWindowMessage(WM_RBUTTONUP, 0, MAKELPARAM(10, 10));
  EXPECT_EQ(GetCapture(), nullptr);
}

TEST_F(FlutterWindowTest, MouseButtonCaptureReleasedAfterAllButtonsReleased) {
  MockFlutterWindow win32window(100, 100);
  MockWindowBindingHandlerDelegate delegate;
  EXPECT_CALL(win32window, OnWindowStateEvent).Times(AnyNumber());
  EXPECT_CALL(delegate, OnWindowStateEvent).Times(AnyNumber());
  win32window.SetView(&delegate);

  HWND window_handle = win32window.FlutterWindow::GetWindowHandle();
  ASSERT_NE(window_handle, nullptr);
  ReleaseCapture();
  ASSERT_EQ(GetCapture(), nullptr);

  EXPECT_CALL(delegate,
              OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonMouseSecondary, 0, 0))
      .Times(1);
  win32window.InjectWindowMessage(WM_RBUTTONDOWN, MK_RBUTTON,
                                  MAKELPARAM(10, 10));
  EXPECT_EQ(GetCapture(), window_handle);

  EXPECT_CALL(delegate,
              OnPointerDown(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonMousePrimary, 0, 0))
      .Times(1);
  win32window.InjectWindowMessage(WM_LBUTTONDOWN, MK_LBUTTON | MK_RBUTTON,
                                  MAKELPARAM(10, 10));
  EXPECT_EQ(GetCapture(), window_handle);

  EXPECT_CALL(delegate, OnPointerUp(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                                    kDefaultPointerDeviceId,
                                    kFlutterPointerButtonMouseSecondary))
      .Times(1);
  win32window.InjectWindowMessage(WM_RBUTTONUP, MK_LBUTTON, MAKELPARAM(10, 10));
  EXPECT_EQ(GetCapture(), window_handle);

  EXPECT_CALL(delegate, OnPointerUp(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                                    kDefaultPointerDeviceId,
                                    kFlutterPointerButtonMousePrimary))
      .Times(1);
  win32window.InjectWindowMessage(WM_LBUTTONUP, 0, MAKELPARAM(10, 10));
  EXPECT_EQ(GetCapture(), nullptr);
}

TEST_F(FlutterWindowTest, MouseMoveWithButtonIgnoredWithoutCapture) {
  MockFlutterWindow win32window(100, 100);
  MockWindowBindingHandlerDelegate delegate;
  EXPECT_CALL(win32window, OnWindowStateEvent).Times(AnyNumber());
  EXPECT_CALL(delegate, OnWindowStateEvent).Times(AnyNumber());
  win32window.SetView(&delegate);

  ReleaseCapture();
  ASSERT_EQ(GetCapture(), nullptr);

  EXPECT_CALL(delegate, OnPointerMove).Times(0);
  win32window.InjectWindowMessage(WM_MOUSEMOVE, MK_LBUTTON, MAKELPARAM(10, 10));
}

TEST_F(FlutterWindowTest, MouseMoveWithButtonDispatchedWithCapture) {
  MockFlutterWindow win32window(100, 100);
  MockWindowBindingHandlerDelegate delegate;
  EXPECT_CALL(win32window, OnWindowStateEvent).Times(AnyNumber());
  EXPECT_CALL(delegate, OnWindowStateEvent).Times(AnyNumber());
  win32window.SetView(&delegate);

  HWND window_handle = win32window.FlutterWindow::GetWindowHandle();
  ASSERT_NE(window_handle, nullptr);
  SetCapture(window_handle);
  ASSERT_EQ(GetCapture(), window_handle);

  EXPECT_CALL(delegate,
              OnPointerMove(10.0, 10.0, kFlutterPointerDeviceKindMouse,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonMousePrimary, 0, 0, 0))
      .Times(1);
  win32window.InjectWindowMessage(WM_MOUSEMOVE, MK_LBUTTON, MAKELPARAM(10, 10));

  ReleaseCapture();
}

TEST_F(FlutterWindowTest, OnTouchPointerDown) {
  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_TOUCH;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_INCONTACT |
                                       POINTER_FLAG_FIRSTBUTTON |
                                       POINTER_FLAG_DOWN;
        }
        return TRUE;
      });

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;
  win32window.SetView(&delegate);

  EXPECT_CALL(delegate, OnPointerDown(55, 60, kFlutterPointerDeviceKindTouch,
                                      kDefaultPointerDeviceId,
                                      kFlutterPointerButtonMousePrimary, 0, 0))
      .Times(1);

  UINT32 pointerId = 1;
  WPARAM wparam = static_cast<WPARAM>(pointerId);
  InjectPointerMessageWithClientPoint(win32window, WM_POINTERDOWN, wparam, 55,
                                      60);
}

TEST_F(FlutterWindowTest, PointerMessageScreenCoordinatesAreConvertedToClient) {
  constexpr int kClientX = 15;
  constexpr int kClientY = 20;

  auto mock_proc_table = std::make_shared<MockWindowsProcTable>();

  EXPECT_CALL(*mock_proc_table, GetPointerInfo(_, _))
      .WillRepeatedly([](UINT32 pointer_id, POINTER_INFO* pointer_info) {
        if (pointer_info != nullptr) {
          pointer_info->pointerType = PT_TOUCH;
          pointer_info->pointerId = pointer_id;
          pointer_info->pointerFlags = POINTER_FLAG_INCONTACT |
                                       POINTER_FLAG_FIRSTBUTTON |
                                       POINTER_FLAG_DOWN;
        }
        return TRUE;
      });

  MockFlutterWindow win32window(100, 100, mock_proc_table);
  MockWindowBindingHandlerDelegate delegate;
  EXPECT_CALL(win32window, OnWindowStateEvent).Times(AnyNumber());
  EXPECT_CALL(delegate, OnWindowStateEvent).Times(AnyNumber());
  win32window.SetView(&delegate);

  HWND parent_window =
      CreateWindowEx(0, L"STATIC", L"", WS_POPUP, 100, 100, 300, 300, nullptr,
                     nullptr, GetModuleHandle(nullptr), nullptr);
  ASSERT_NE(parent_window, nullptr);

  HWND flutter_window = win32window.FlutterWindow::GetWindowHandle();
  ASSERT_NE(flutter_window, nullptr);
  ASSERT_NE(SetParent(flutter_window, parent_window), nullptr);
  ASSERT_TRUE(SetWindowPos(flutter_window, nullptr, 25, 35, 100, 100,
                           SWP_NOZORDER | SWP_NOACTIVATE));

  POINT pointer_point = {kClientX, kClientY};
  ASSERT_TRUE(ClientToScreen(flutter_window, &pointer_point));

  EXPECT_CALL(delegate,
              OnPointerDown(kClientX, kClientY, kFlutterPointerDeviceKindTouch,
                            kDefaultPointerDeviceId,
                            kFlutterPointerButtonMousePrimary, 0, 0))
      .Times(1);

  win32window.InjectWindowMessage(WM_POINTERDOWN, /*wparam=*/1,
                                  MAKELPARAM(pointer_point.x, pointer_point.y));

  EXPECT_NE(SetParent(flutter_window, HWND_MESSAGE), nullptr);
  DestroyWindow(parent_window);
}

// Tests that calls to OnScroll in turn calls GetScrollOffsetMultiplier
// for mapping scroll ticks to pixels.
TEST_F(FlutterWindowTest, OnScrollCallsGetScrollOffsetMultiplier) {
  MockFlutterWindow win32window;
  MockWindowBindingHandlerDelegate delegate;
  EXPECT_CALL(win32window, OnWindowStateEvent).Times(AnyNumber());
  win32window.SetView(&delegate);

  EXPECT_CALL(win32window, GetWindowHandle).WillOnce([&win32window]() {
    return win32window.FlutterWindow::GetWindowHandle();
  });
  EXPECT_CALL(win32window, GetScrollOffsetMultiplier).WillOnce(Return(120.0f));

  EXPECT_CALL(delegate,
              OnScroll(_, _, 0, 0, 120.0f, kFlutterPointerDeviceKindMouse,
                       kDefaultPointerDeviceId))
      .Times(1);

  win32window.OnScroll(0.0f, 0.0f, kFlutterPointerDeviceKindMouse,
                       kDefaultPointerDeviceId);
}

TEST_F(FlutterWindowTest, OnWindowRepaint) {
  MockFlutterWindow win32window;
  MockWindowBindingHandlerDelegate delegate;
  EXPECT_CALL(win32window, OnWindowStateEvent).Times(AnyNumber());
  win32window.SetView(&delegate);

  EXPECT_CALL(delegate, OnWindowRepaint()).Times(1);

  win32window.InjectWindowMessage(WM_PAINT, 0, 0);
}

TEST_F(FlutterWindowTest, OnThemeChange) {
  MockFlutterWindow win32window;
  MockWindowBindingHandlerDelegate delegate;
  EXPECT_CALL(win32window, OnWindowStateEvent).Times(AnyNumber());
  win32window.SetView(&delegate);

  EXPECT_CALL(delegate, OnHighContrastChanged).Times(1);

  win32window.InjectWindowMessage(WM_THEMECHANGED, 0, 0);
}

// The window should return no root accessibility node if
// it isn't attached to a view.
// Regression test for https://github.com/flutter/flutter/issues/129791
TEST_F(FlutterWindowTest, AccessibilityNodeWithoutView) {
  MockFlutterWindow win32window;

  EXPECT_EQ(win32window.GetNativeViewAccessible(), nullptr);
}

// Ensure that announcing the alert propagates the message to the alert node.
// Different screen readers use different properties for alerts.
TEST_F(FlutterWindowTest, AlertNode) {
  std::unique_ptr<FlutterWindowsEngine> engine =
      FlutterWindowsEngineBuilder{GetContext()}.Build();
  auto win32window = std::make_unique<MockFlutterWindow>();
  EXPECT_CALL(*win32window.get(), GetAxFragmentRootDelegate())
      .WillRepeatedly(Return(nullptr));
  EXPECT_CALL(*win32window.get(), OnWindowStateEvent).Times(AnyNumber());
  EXPECT_CALL(*win32window.get(), GetWindowHandle).Times(AnyNumber());
  MockFlutterWindowsView view{engine.get(), std::move(win32window)};
  std::wstring message = L"Test alert";
  EXPECT_CALL(view, NotifyWinEventWrapper(_, ax::mojom::Event::kAlert))
      .Times(1);
  view.AnnounceAlert(message);

  IAccessible* alert = view.AlertNode();
  VARIANT self{.vt = VT_I4, .lVal = CHILDID_SELF};
  BSTR strptr;
  alert->get_accName(self, &strptr);
  EXPECT_EQ(message, strptr);

  alert->get_accDescription(self, &strptr);
  EXPECT_EQ(message, strptr);

  alert->get_accValue(self, &strptr);
  EXPECT_EQ(message, strptr);

  VARIANT role;
  alert->get_accRole(self, &role);
  EXPECT_EQ(role.vt, VT_I4);
  EXPECT_EQ(role.lVal, ROLE_SYSTEM_ALERT);
}

TEST_F(FlutterWindowTest, LifecycleFocusMessages) {
  MockFlutterWindow win32window;
  EXPECT_CALL(win32window, GetWindowHandle)
      .WillRepeatedly(Return(reinterpret_cast<HWND>(1)));
  MockWindowBindingHandlerDelegate delegate;

  WindowStateEvent last_event;
  EXPECT_CALL(delegate, OnWindowStateEvent)
      .WillRepeatedly([&last_event](HWND hwnd, WindowStateEvent event) {
        last_event = event;
      });
  EXPECT_CALL(win32window, OnWindowStateEvent)
      .WillRepeatedly([&](WindowStateEvent event) {
        win32window.FlutterWindow::OnWindowStateEvent(event);
      });
  EXPECT_CALL(win32window, OnResize).Times(AnyNumber());

  win32window.SetView(&delegate);

  win32window.InjectWindowMessage(WM_SIZE, 0, 0);
  EXPECT_EQ(last_event, WindowStateEvent::kHide);

  win32window.InjectWindowMessage(WM_SIZE, 0, MAKEWORD(1, 1));
  EXPECT_EQ(last_event, WindowStateEvent::kShow);

  EXPECT_CALL(delegate, OnFocus(Eq(FlutterViewFocusState::kFocused),
                                Eq(FlutterViewFocusDirection::kUndefined)))
      .Times(1);
  win32window.InjectWindowMessage(WM_SETFOCUS, 0, 0);
  EXPECT_EQ(last_event, WindowStateEvent::kFocus);

  EXPECT_CALL(delegate, OnFocus(Eq(FlutterViewFocusState::kUnfocused),
                                Eq(FlutterViewFocusDirection::kUndefined)))
      .Times(1);
  win32window.InjectWindowMessage(WM_KILLFOCUS, 0, 0);
  EXPECT_EQ(last_event, WindowStateEvent::kUnfocus);
}

TEST_F(FlutterWindowTest, CachedLifecycleMessage) {
  MockFlutterWindow win32window;
  EXPECT_CALL(win32window, GetWindowHandle)
      .WillRepeatedly(Return(reinterpret_cast<HWND>(1)));
  EXPECT_CALL(win32window, OnWindowStateEvent)
      .WillRepeatedly([&](WindowStateEvent event) {
        win32window.FlutterWindow::OnWindowStateEvent(event);
      });
  EXPECT_CALL(win32window, OnResize).Times(1);

  // Restore
  win32window.InjectWindowMessage(WM_SIZE, 0, MAKEWORD(1, 1));

  // Focus
  win32window.InjectWindowMessage(WM_SETFOCUS, 0, 0);

  MockWindowBindingHandlerDelegate delegate;
  bool focused = false;
  bool restored = false;
  EXPECT_CALL(delegate, OnWindowStateEvent)
      .WillRepeatedly([&](HWND hwnd, WindowStateEvent event) {
        if (event == WindowStateEvent::kFocus) {
          focused = true;
        } else if (event == WindowStateEvent::kShow) {
          restored = true;
        }
      });

  EXPECT_CALL(delegate, OnFocus(Eq(FlutterViewFocusState::kFocused),
                                Eq(FlutterViewFocusDirection::kUndefined)))
      .Times(1);
  win32window.SetView(&delegate);
  EXPECT_TRUE(focused);
  EXPECT_TRUE(restored);
}

}  // namespace testing
}  // namespace flutter
