// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/pointer_event_converter.h"

#include <linux/input-event-codes.h>

#include <vector>

#include "gtest/gtest.h"

namespace flutter {
namespace testing {

namespace {

constexpr FlutterViewId kViewId = 7;

class TestDelegate : public PointerEventConverter::Delegate {
 public:
  double GetPointerScale() override { return scale; }

  void SendPointerEvents(const FlutterPointerEvent* new_events,
                         size_t count) override {
    events.insert(events.end(), new_events, new_events + count);
  }

  void OnPointerEntered() override {
    // The cursor is set before the framework sees the pointer.
    entered_events.push_back(events.size());
  }

  double scale = 1.0;
  std::vector<FlutterPointerEvent> events;

  // The number of events sent before each OnPointerEntered call.
  std::vector<size_t> entered_events;
};

}  // namespace

TEST(PointerEventConverterTest, MouseClick) {
  TestDelegate delegate;
  delegate.scale = 2.0;
  PointerEventConverter converter(&delegate, kViewId);

  converter.OnPointerEnter(1000, 10, 20);
  converter.OnPointerMotion(2000, 11, 21);
  converter.OnPointerButton(3000, BTN_LEFT, true);
  converter.OnPointerButton(4000, BTN_RIGHT, true);
  converter.OnPointerMotion(5000, 12, 22);
  converter.OnPointerButton(6000, BTN_LEFT, false);
  converter.OnPointerButton(7000, BTN_RIGHT, false);
  converter.OnPointerLeave(8000);

  ASSERT_EQ(delegate.events.size(), 8u);
  const FlutterPointerPhase phases[] = {kAdd,  kHover, kDown, kMove,
                                        kMove, kMove,  kUp,   kRemove};
  const int64_t buttons[] = {
      0,
      0,
      kFlutterPointerButtonMousePrimary,
      kFlutterPointerButtonMousePrimary | kFlutterPointerButtonMouseSecondary,
      kFlutterPointerButtonMousePrimary | kFlutterPointerButtonMouseSecondary,
      kFlutterPointerButtonMouseSecondary,
      0,
      0};
  for (size_t i = 0; i < delegate.events.size(); i++) {
    const FlutterPointerEvent& event = delegate.events[i];
    EXPECT_EQ(event.phase, phases[i]) << i;
    EXPECT_EQ(event.buttons, buttons[i]) << i;
    EXPECT_EQ(event.timestamp, (i + 1) * 1000) << i;
    EXPECT_EQ(event.device_kind, kFlutterPointerDeviceKindMouse);
    EXPECT_EQ(event.view_id, kViewId);
    EXPECT_EQ(event.struct_size, sizeof(FlutterPointerEvent));
  }
  // Positions are in physical pixels.
  EXPECT_EQ(delegate.events[0].x, 20);
  EXPECT_EQ(delegate.events[0].y, 40);
  EXPECT_EQ(delegate.events[4].x, 24);
  EXPECT_EQ(delegate.events[4].y, 44);
}

TEST(PointerEventConverterTest, EnterNotifiesDelegate) {
  TestDelegate delegate;
  PointerEventConverter converter(&delegate, kViewId);

  converter.OnPointerEnter(0, 0, 0);
  converter.OnPointerLeave(0);
  converter.OnPointerEnter(0, 0, 0);

  EXPECT_EQ(delegate.entered_events, (std::vector<size_t>{0, 2}));
}

TEST(PointerEventConverterTest, IgnoresUnknownAndRepeatedButtons) {
  TestDelegate delegate;
  PointerEventConverter converter(&delegate, kViewId);

  converter.OnPointerEnter(0, 0, 0);
  converter.OnPointerButton(0, BTN_TASK, true);
  converter.OnPointerButton(0, BTN_LEFT, false);
  converter.OnPointerButton(0, BTN_SIDE, true);
  converter.OnPointerButton(0, BTN_SIDE, true);
  converter.OnPointerButton(0, BTN_SIDE, false);

  ASSERT_EQ(delegate.events.size(), 3u);
  EXPECT_EQ(delegate.events[1].phase, kDown);
  EXPECT_EQ(delegate.events[1].buttons, kFlutterPointerButtonMouseBack);
  EXPECT_EQ(delegate.events[2].phase, kUp);
}

TEST(PointerEventConverterTest, IgnoresEventsOutsideView) {
  TestDelegate delegate;
  PointerEventConverter converter(&delegate, kViewId);

  converter.OnPointerMotion(0, 1, 1);
  converter.OnPointerButton(0, BTN_LEFT, true);
  converter.OnPointerScroll(0, {.dy = 10});
  converter.OnPointerLeave(0);

  EXPECT_TRUE(delegate.events.empty());
}

TEST(PointerEventConverterTest, LeaveReleasesButtons) {
  TestDelegate delegate;
  PointerEventConverter converter(&delegate, kViewId);

  converter.OnPointerEnter(0, 0, 0);
  converter.OnPointerButton(0, BTN_LEFT, true);
  converter.OnPointerLeave(0);
  converter.OnPointerEnter(0, 0, 0);
  // The button was released outside the view.
  converter.OnPointerButton(0, BTN_LEFT, false);
  converter.OnPointerMotion(0, 1, 1);

  ASSERT_EQ(delegate.events.size(), 5u);
  EXPECT_EQ(delegate.events[2].phase, kRemove);
  EXPECT_EQ(delegate.events[4].phase, kHover);
  EXPECT_EQ(delegate.events[4].buttons, 0);
}

TEST(PointerEventConverterTest, WheelScroll) {
  TestDelegate delegate;
  delegate.scale = 2.0;
  PointerEventConverter converter(&delegate, kViewId);

  converter.OnPointerEnter(0, 5, 6);
  converter.OnPointerScroll(
      1000, {.source = WL_POINTER_AXIS_SOURCE_WHEEL, .dx = -10, .dy = 10});

  ASSERT_EQ(delegate.events.size(), 2u);
  const FlutterPointerEvent& event = delegate.events[1];
  EXPECT_EQ(event.phase, kHover);
  EXPECT_EQ(event.signal_kind, kFlutterPointerSignalKindScroll);
  EXPECT_EQ(event.device_kind, kFlutterPointerDeviceKindMouse);
  // One wheel step scrolls 53 logical pixels.
  EXPECT_DOUBLE_EQ(event.scroll_delta_x, -106);
  EXPECT_DOUBLE_EQ(event.scroll_delta_y, 106);
  EXPECT_EQ(event.x, 10);
  EXPECT_EQ(event.y, 12);
}

TEST(PointerEventConverterTest, TouchpadPan) {
  TestDelegate delegate;
  PointerEventConverter converter(&delegate, kViewId);

  converter.OnPointerEnter(0, 0, 0);
  PointerScroll scroll = {.source = WL_POINTER_AXIS_SOURCE_FINGER, .dy = 10};
  converter.OnPointerScroll(1000, scroll);
  converter.OnPointerScroll(2000, scroll);
  converter.OnPointerScroll(
      3000, {.source = WL_POINTER_AXIS_SOURCE_FINGER, .stop = true});
  // A stop without a pan in progress is ignored.
  converter.OnPointerScroll(
      4000, {.source = WL_POINTER_AXIS_SOURCE_FINGER, .stop = true});

  ASSERT_EQ(delegate.events.size(), 5u);
  EXPECT_EQ(delegate.events[1].phase, kPanZoomStart);
  EXPECT_EQ(delegate.events[2].phase, kPanZoomUpdate);
  EXPECT_DOUBLE_EQ(delegate.events[2].pan_y, -53);
  EXPECT_EQ(delegate.events[3].phase, kPanZoomUpdate);
  EXPECT_DOUBLE_EQ(delegate.events[3].pan_y, -106);
  EXPECT_DOUBLE_EQ(delegate.events[3].scale, 1.0);
  EXPECT_EQ(delegate.events[4].phase, kPanZoomEnd);
  for (size_t i = 1; i < delegate.events.size(); i++) {
    EXPECT_EQ(delegate.events[i].device_kind,
              kFlutterPointerDeviceKindTrackpad);
    EXPECT_NE(delegate.events[i].device, delegate.events[0].device);
  }
}

TEST(PointerEventConverterTest, LeaveEndsPan) {
  TestDelegate delegate;
  PointerEventConverter converter(&delegate, kViewId);

  converter.OnPointerEnter(0, 0, 0);
  converter.OnPointerScroll(1000,
                            {.source = WL_POINTER_AXIS_SOURCE_FINGER, .dx = 1});
  converter.OnPointerLeave(2000);

  ASSERT_EQ(delegate.events.size(), 5u);
  EXPECT_EQ(delegate.events[3].phase, kPanZoomEnd);
  EXPECT_EQ(delegate.events[4].phase, kRemove);
}

}  // namespace testing
}  // namespace flutter
