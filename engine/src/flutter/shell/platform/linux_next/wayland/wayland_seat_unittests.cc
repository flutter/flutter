// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/wayland/wayland_seat.h"

#include <linux/input-event-codes.h>

#include <ctime>
#include <memory>
#include <sstream>
#include <string>
#include <vector>

#include "flutter/shell/platform/linux_next/event_loop.h"
#include "flutter/shell/platform/linux_next/testing/fake_wayland_compositor.h"
#include "flutter/shell/platform/linux_next/wayland/wayland_display.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"

namespace flutter::testing {

namespace {

using ::testing::ElementsAre;
using ::testing::IsEmpty;

uint64_t MonotonicMillis() {
  timespec time;
  clock_gettime(CLOCK_MONOTONIC, &time);
  return static_cast<uint64_t>(time.tv_sec) * 1000 + time.tv_nsec / 1000000;
}

class TestWindowDelegate : public Window::Delegate {
 public:
  void OnWindowConfigure() override {}
  void OnWindowClose() override {}
};

// Records the events received, formatted as strings.
class TestInputHandler : public InputHandler {
 public:
  void OnPointerEnter(uint64_t time, double x, double y) override {
    Record(time) << "enter(" << x << ", " << y << ")";
  }

  void OnPointerLeave(uint64_t time) override { Record(time) << "leave"; }

  void OnPointerMotion(uint64_t time, double x, double y) override {
    Record(time) << "motion(" << x << ", " << y << ")";
  }

  void OnPointerButton(uint64_t time, uint32_t button, bool pressed) override {
    Record(time) << "button(" << button << ", "
                 << (pressed ? "pressed" : "released") << ")";
  }

  void OnPointerScroll(uint64_t time, const PointerScroll& scroll) override {
    Record(time) << "scroll(" << scroll.source << ", " << scroll.dx << ", "
                 << scroll.dy << (scroll.stop ? ", stop" : "") << ")";
  }

  std::vector<std::string> TakeEvents() {
    std::vector<std::string> result;
    for (const auto& event : events_) {
      result.push_back(event.str());
    }
    events_.clear();
    return result;
  }

  std::vector<uint64_t> times;

 private:
  std::ostringstream& Record(uint64_t time) {
    times.push_back(time);
    events_.emplace_back();
    return events_.back();
  }

  std::vector<std::ostringstream> events_;
};

class WaylandSeatTest : public ::testing::Test {
 protected:
  void SetUp() override {
    seat_global_ = compositor_.AddGlobal(&wl_seat_interface, 5);
    FlutterLinuxResult result;
    display_ = WaylandDisplay::Create(&event_loop_, &result);
    ASSERT_EQ(result, kFlutterLinuxResultSuccess);
    window_ = display_->CreateWindow(&window_delegate_,
                                     {.width = 800, .height = 600});
    ASSERT_NE(window_, nullptr);
    window_->SetInputHandler(&handler_);
    surface_ = compositor_.GetObject("wl_surface");

    compositor_.SendEvent(compositor_.GetObject("wl_seat"), "capabilities",
                          {UintArgument(WL_SEAT_CAPABILITY_POINTER)});
    Roundtrip();
    pointer_ = compositor_.GetObject("wl_pointer");
    ASSERT_NE(pointer_, nullptr);
  }

  void TearDown() override {
    if (window_) {
      window_->SetInputHandler(nullptr);
    }
    window_.reset();
    display_.reset();
  }

  // Processes the events sent by the compositor, and has the compositor
  // process the requests made in response.
  void Roundtrip() {
    ASSERT_GE(wl_display_roundtrip(display_->display()), 0);
    ASSERT_GE(wl_display_roundtrip(display_->display()), 0);
  }

  void SendPointerEvent(const std::string& event,
                        std::vector<wl_argument> args = {}) {
    compositor_.SendEvent(pointer_, event, std::move(args));
  }

  void SendEnter(double x, double y) {
    SendPointerEvent("enter", {UintArgument(compositor_.NextSerial()),
                               ObjectArgument(surface_), FixedArgument(x),
                               FixedArgument(y)});
    SendPointerEvent("frame");
  }

  void SendAxis(uint32_t axis, double value) {
    SendPointerEvent("axis", {UintArgument(MonotonicMillis()),
                              UintArgument(axis), FixedArgument(value)});
  }

  FakeWaylandCompositor compositor_;
  wl_global* seat_global_ = nullptr;
  EventLoop event_loop_;
  std::unique_ptr<WaylandDisplay> display_;
  TestWindowDelegate window_delegate_;
  std::unique_ptr<Window> window_;
  TestInputHandler handler_;
  wl_resource* surface_ = nullptr;
  wl_resource* pointer_ = nullptr;
};

}  // namespace

TEST_F(WaylandSeatTest, PointerEvents) {
  SendEnter(10, 20);
  SendPointerEvent("motion", {UintArgument(MonotonicMillis()),
                              FixedArgument(15.5), FixedArgument(20.25)});
  SendPointerEvent("frame");
  SendPointerEvent(
      "button",
      {UintArgument(compositor_.NextSerial()), UintArgument(MonotonicMillis()),
       UintArgument(BTN_LEFT), UintArgument(WL_POINTER_BUTTON_STATE_PRESSED)});
  SendPointerEvent("frame");
  SendPointerEvent(
      "button",
      {UintArgument(compositor_.NextSerial()), UintArgument(MonotonicMillis()),
       UintArgument(BTN_LEFT), UintArgument(WL_POINTER_BUTTON_STATE_RELEASED)});
  SendPointerEvent("frame");
  SendPointerEvent("leave", {UintArgument(compositor_.NextSerial()),
                             ObjectArgument(surface_)});
  SendPointerEvent("frame");
  Roundtrip();

  EXPECT_THAT(
      handler_.TakeEvents(),
      ElementsAre("enter(10, 20)", "motion(15.5, 20.25)",
                  "button(272, pressed)", "button(272, released)", "leave"));
}

TEST_F(WaylandSeatTest, EventTimes) {
  SendEnter(10, 20);
  uint64_t time = MonotonicMillis() - 5;
  SendPointerEvent("motion",
                   {UintArgument(time), FixedArgument(11), FixedArgument(20)});
  // Times from too long ago are assumed to use a different clock.
  SendPointerEvent("motion", {UintArgument(time - 60000), FixedArgument(12),
                              FixedArgument(20)});
  uint64_t start = MonotonicMillis() * 1000;
  Roundtrip();
  uint64_t end = MonotonicMillis() * 1000;

  ASSERT_EQ(handler_.times.size(), 3u);
  EXPECT_EQ(handler_.times[1], time * 1000);
  EXPECT_GE(handler_.times[2], start);
  EXPECT_LE(handler_.times[2], end);
}

TEST_F(WaylandSeatTest, ScrollIsGroupedByFrame) {
  SendEnter(10, 20);
  SendPointerEvent("axis_source",
                   {UintArgument(WL_POINTER_AXIS_SOURCE_FINGER)});
  SendAxis(WL_POINTER_AXIS_VERTICAL_SCROLL, 3);
  SendAxis(WL_POINTER_AXIS_HORIZONTAL_SCROLL, -2);
  SendPointerEvent("frame");
  SendPointerEvent("axis_source",
                   {UintArgument(WL_POINTER_AXIS_SOURCE_FINGER)});
  SendPointerEvent("axis_stop",
                   {UintArgument(MonotonicMillis()),
                    UintArgument(WL_POINTER_AXIS_VERTICAL_SCROLL)});
  SendPointerEvent("frame");
  SendAxis(WL_POINTER_AXIS_VERTICAL_SCROLL, 10);
  SendPointerEvent(
      "axis_discrete",
      {UintArgument(WL_POINTER_AXIS_VERTICAL_SCROLL), IntArgument(1)});
  SendPointerEvent("frame");
  Roundtrip();

  EXPECT_THAT(handler_.TakeEvents(),
              ElementsAre("enter(10, 20)", "scroll(1, -2, 3)",
                          "scroll(1, 0, 0, stop)", "scroll(0, 0, 10)"));
}

TEST_F(WaylandSeatTest, LeaveSendsPendingScroll) {
  SendEnter(10, 20);
  SendAxis(WL_POINTER_AXIS_VERTICAL_SCROLL, 10);
  SendPointerEvent("leave", {UintArgument(compositor_.NextSerial()),
                             ObjectArgument(surface_)});
  Roundtrip();

  EXPECT_THAT(handler_.TakeEvents(),
              ElementsAre("enter(10, 20)", "scroll(0, 0, 10)", "leave"));
}

TEST_F(WaylandSeatTest, EventsWithoutHandler) {
  window_->SetInputHandler(nullptr);
  SendEnter(10, 20);
  SendPointerEvent("motion", {UintArgument(MonotonicMillis()),
                              FixedArgument(11), FixedArgument(20)});
  SendPointerEvent("frame");
  Roundtrip();

  EXPECT_THAT(handler_.TakeEvents(), IsEmpty());
}

TEST_F(WaylandSeatTest, RemovingHandlerClearsFocus) {
  SendEnter(10, 20);
  Roundtrip();
  window_->SetInputHandler(nullptr);
  window_->SetInputHandler(&handler_);
  SendPointerEvent("motion", {UintArgument(MonotonicMillis()),
                              FixedArgument(11), FixedArgument(20)});
  SendPointerEvent("frame");
  Roundtrip();

  EXPECT_THAT(handler_.TakeEvents(), ElementsAre("enter(10, 20)"));
}

TEST_F(WaylandSeatTest, RemovingPointerCapabilityLeaves) {
  SendEnter(10, 20);
  compositor_.SendEvent(compositor_.GetObject("wl_seat"), "capabilities",
                        {UintArgument(0)});
  Roundtrip();

  EXPECT_THAT(handler_.TakeEvents(), ElementsAre("enter(10, 20)", "leave"));
  EXPECT_THAT(compositor_.GetRequests("wl_pointer"), ElementsAre("release()"));
  EXPECT_THAT(compositor_.GetObjects("wl_pointer"), IsEmpty());
}

TEST_F(WaylandSeatTest, RemovingSeat) {
  window_->SetInputHandler(nullptr);
  compositor_.RemoveGlobal(seat_global_);
  Roundtrip();

  EXPECT_EQ(display_->seat(), nullptr);
  EXPECT_THAT(compositor_.GetObjects("wl_seat"), IsEmpty());
}

}  // namespace flutter::testing
