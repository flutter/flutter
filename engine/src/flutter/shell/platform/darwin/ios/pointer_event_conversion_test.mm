// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "flutter/shell/platform/darwin/ios/pointer_event_conversion.h"

#import <XCTest/XCTest.h>

#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"

FLUTTER_ASSERT_ARC

@interface PointerEventConversionTest : XCTestCase
@end

@implementation PointerEventConversionTest

- (void)testPhases {
  struct Case {
    FlutterPointerPhase phase;
    flutter::PointerData::Change expected;
  };
  const Case cases[] = {
      {kCancel, flutter::PointerData::Change::kCancel},
      {kUp, flutter::PointerData::Change::kUp},
      {kDown, flutter::PointerData::Change::kDown},
      {kMove, flutter::PointerData::Change::kMove},
      {kAdd, flutter::PointerData::Change::kAdd},
      {kRemove, flutter::PointerData::Change::kRemove},
      {kHover, flutter::PointerData::Change::kHover},
      {kPanZoomStart, flutter::PointerData::Change::kPanZoomStart},
      {kPanZoomUpdate, flutter::PointerData::Change::kPanZoomUpdate},
      {kPanZoomEnd, flutter::PointerData::Change::kPanZoomEnd},
  };

  for (const Case& c : cases) {
    FlutterIOSPointerEvent event{};
    event.base.struct_size = sizeof(FlutterPointerEvent);
    event.base.phase = c.phase;
    flutter::PointerData data = flutter::ConvertIOSPointerEventToPointerData(event);
    XCTAssertEqual(data.change, c.expected);
  }
}

- (void)testDeviceKinds {
  struct Case {
    FlutterPointerDeviceKind kind;
    flutter::PointerData::DeviceKind expected;
  };
  const Case cases[] = {
      {kFlutterPointerDeviceKindMouse, flutter::PointerData::DeviceKind::kMouse},
      {kFlutterPointerDeviceKindTouch, flutter::PointerData::DeviceKind::kTouch},
      {kFlutterPointerDeviceKindStylus, flutter::PointerData::DeviceKind::kStylus},
      {kFlutterPointerDeviceKindTrackpad, flutter::PointerData::DeviceKind::kTrackpad},
      {kFlutterPointerDeviceKindInvertedStylus, flutter::PointerData::DeviceKind::kInvertedStylus},
  };

  for (const Case& c : cases) {
    FlutterIOSPointerEvent event{};
    event.base.struct_size = sizeof(FlutterPointerEvent);
    event.base.device_kind = c.kind;
    flutter::PointerData data = flutter::ConvertIOSPointerEventToPointerData(event);
    XCTAssertEqual(data.kind, c.expected);
  }
}

- (void)testSignalKinds {
  struct Case {
    FlutterPointerSignalKind kind;
    flutter::PointerData::SignalKind expected;
  };
  const Case cases[] = {
      {kFlutterPointerSignalKindNone, flutter::PointerData::SignalKind::kNone},
      {kFlutterPointerSignalKindScroll, flutter::PointerData::SignalKind::kScroll},
      {kFlutterPointerSignalKindScrollInertiaCancel,
       flutter::PointerData::SignalKind::kScrollInertiaCancel},
      {kFlutterPointerSignalKindScale, flutter::PointerData::SignalKind::kScale},
  };

  for (const Case& c : cases) {
    FlutterIOSPointerEvent event{};
    event.base.struct_size = sizeof(FlutterPointerEvent);
    event.base.signal_kind = c.kind;
    flutter::PointerData data = flutter::ConvertIOSPointerEventToPointerData(event);
    XCTAssertEqual(data.signal_kind, c.expected);
  }
}

- (void)testStylusAndGeometryFields {
  FlutterIOSPointerEvent event{};
  event.base.struct_size = sizeof(FlutterPointerEvent);
  event.base.phase = kDown;
  event.base.timestamp = 123456;
  event.base.x = 100.5;
  event.base.y = 200.25;
  event.base.device_kind = kFlutterPointerDeviceKindStylus;
  event.base.buttons = kFlutterPointerButtonMousePrimary;
  event.base.view_id = 42;
  event.base.pressure = 0.75;
  event.base.pressure_min = 0.25;
  event.base.pressure_max = 4.0;
  event.device_id = 0x123456789ABCLL;
  event.radius_major = 8.0;
  event.radius_min = 6.5;
  event.radius_max = 9.5;
  event.tilt = 0.5;
  event.orientation = -0.25;

  flutter::PointerData data = flutter::ConvertIOSPointerEventToPointerData(event);

  XCTAssertEqual(data.time_stamp, 123456);
  XCTAssertEqual(data.change, flutter::PointerData::Change::kDown);
  XCTAssertEqual(data.kind, flutter::PointerData::DeviceKind::kStylus);
  XCTAssertEqual(data.device, 0x123456789ABCLL);
  XCTAssertEqual(data.view_id, 42);
  XCTAssertEqual(data.pointer_identifier, 0);
  XCTAssertEqual(data.physical_x, 100.5);
  XCTAssertEqual(data.physical_y, 200.25);
  XCTAssertEqual(data.physical_delta_x, 0.0);
  XCTAssertEqual(data.physical_delta_y, 0.0);
  XCTAssertEqual(data.buttons, flutter::kPointerButtonMousePrimary);
  XCTAssertEqual(data.pressure, 0.75);
  XCTAssertEqual(data.pressure_min, 0.25);
  XCTAssertEqual(data.pressure_max, 4.0);
  XCTAssertEqual(data.radius_major, 8.0);
  XCTAssertEqual(data.radius_min, 6.5);
  XCTAssertEqual(data.radius_max, 9.5);
  XCTAssertEqual(data.tilt, 0.5);
  XCTAssertEqual(data.orientation, -0.25);
}

- (void)testScrollAndPanZoomFieldsAndFallbackDeviceId {
  FlutterIOSPointerEvent event{};
  event.base.struct_size = sizeof(FlutterPointerEvent);
  event.base.phase = kPanZoomUpdate;
  event.base.device = 7;
  event.base.device_kind = kFlutterPointerDeviceKindTrackpad;
  event.base.signal_kind = kFlutterPointerSignalKindScroll;
  event.base.scroll_delta_x = 12.0;
  event.base.scroll_delta_y = -24.0;
  event.base.pan_x = 30.0;
  event.base.pan_y = 40.0;
  event.base.scale = 1.5;
  event.base.rotation = 0.75;

  flutter::PointerData data = flutter::ConvertIOSPointerEventToPointerData(event);

  XCTAssertEqual(data.device, 7);
  XCTAssertEqual(data.scroll_delta_x, 12.0);
  XCTAssertEqual(data.scroll_delta_y, -24.0);
  XCTAssertEqual(data.pan_x, 30.0);
  XCTAssertEqual(data.pan_y, 40.0);
  XCTAssertEqual(data.pan_delta_x, 0.0);
  XCTAssertEqual(data.pan_delta_y, 0.0);
  XCTAssertEqual(data.scale, 1.5);
  XCTAssertEqual(data.rotation, 0.75);
}

- (void)testConvertPacketBatch {
  FlutterIOSPointerEvent events[2] = {};
  events[0].base.struct_size = sizeof(FlutterPointerEvent);
  events[0].base.phase = kUp;
  events[0].base.x = 10.0;
  events[0].device_id = 1;

  events[1].base.struct_size = sizeof(FlutterPointerEvent);
  events[1].base.phase = kRemove;
  events[1].base.x = 10.0;
  events[1].device_id = 1;

  std::unique_ptr<flutter::PointerDataPacket> packet =
      flutter::ConvertIOSPointerEventsToPointerDataPacket(events, 2);

  XCTAssertEqual(packet->GetLength(), 2u);
  XCTAssertEqual(packet->GetPointerData(0).change, flutter::PointerData::Change::kUp);
  XCTAssertEqual(packet->GetPointerData(0).device, 1);
  XCTAssertEqual(packet->GetPointerData(1).change, flutter::PointerData::Change::kRemove);
  XCTAssertEqual(packet->GetPointerData(1).device, 1);
}

- (void)testConvertEmptyPacketWithNullEvents {
  std::unique_ptr<flutter::PointerDataPacket> packet =
      flutter::ConvertIOSPointerEventsToPointerDataPacket(nullptr, 0);
  XCTAssertEqual(packet->GetLength(), 0u);
}

@end
