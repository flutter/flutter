// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/darwin/ios/pointer_event_conversion.h"

#include "flutter/fml/logging.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"

FLUTTER_ASSERT_ARC

namespace flutter {

namespace {

PointerData::Change ToPointerDataChange(FlutterPointerPhase phase) {
  switch (phase) {
    case kCancel:
      return PointerData::Change::kCancel;
    case kUp:
      return PointerData::Change::kUp;
    case kDown:
      return PointerData::Change::kDown;
    case kMove:
      return PointerData::Change::kMove;
    case kAdd:
      return PointerData::Change::kAdd;
    case kRemove:
      return PointerData::Change::kRemove;
    case kHover:
      return PointerData::Change::kHover;
    case kPanZoomStart:
      return PointerData::Change::kPanZoomStart;
    case kPanZoomUpdate:
      return PointerData::Change::kPanZoomUpdate;
    case kPanZoomEnd:
      return PointerData::Change::kPanZoomEnd;
  }
  return PointerData::Change::kCancel;
}

PointerData::DeviceKind ToPointerDataDeviceKind(FlutterPointerDeviceKind kind) {
  switch (kind) {
    case kFlutterPointerDeviceKindMouse:
      return PointerData::DeviceKind::kMouse;
    case kFlutterPointerDeviceKindTouch:
      return PointerData::DeviceKind::kTouch;
    case kFlutterPointerDeviceKindStylus:
      return PointerData::DeviceKind::kStylus;
    case kFlutterPointerDeviceKindTrackpad:
      return PointerData::DeviceKind::kTrackpad;
    case kFlutterPointerDeviceKindInvertedStylus:
      return PointerData::DeviceKind::kInvertedStylus;
  }
  return PointerData::DeviceKind::kMouse;
}

PointerData::SignalKind ToPointerDataSignalKind(FlutterPointerSignalKind kind) {
  switch (kind) {
    case kFlutterPointerSignalKindNone:
      return PointerData::SignalKind::kNone;
    case kFlutterPointerSignalKindScroll:
      return PointerData::SignalKind::kScroll;
    case kFlutterPointerSignalKindScrollInertiaCancel:
      return PointerData::SignalKind::kScrollInertiaCancel;
    case kFlutterPointerSignalKindScale:
      return PointerData::SignalKind::kScale;
  }
  return PointerData::SignalKind::kNone;
}

}  // namespace

PointerData ConvertIOSPointerEventToPointerData(const FlutterIOSPointerEvent& event) {
  const FlutterPointerEvent& base = event.base;
  FML_DCHECK(base.struct_size == sizeof(FlutterPointerEvent));
  PointerData pointer_data{};
  pointer_data.Clear();

  pointer_data.time_stamp = static_cast<int64_t>(base.timestamp);
  pointer_data.change = ToPointerDataChange(base.phase);
  pointer_data.kind = ToPointerDataDeviceKind(base.device_kind);
  pointer_data.signal_kind = ToPointerDataSignalKind(base.signal_kind);
  pointer_data.device = event.device_id != 0 ? event.device_id : base.device;
  pointer_data.view_id = base.view_id;

  // Pointer identifier and deltas are generated in pointer_data_packet_converter.cc.
  pointer_data.pointer_identifier = 0;
  pointer_data.physical_x = base.x;
  pointer_data.physical_y = base.y;
  pointer_data.physical_delta_x = 0.0;
  pointer_data.physical_delta_y = 0.0;

  pointer_data.buttons = base.buttons;
  pointer_data.scroll_delta_x = base.scroll_delta_x;
  pointer_data.scroll_delta_y = base.scroll_delta_y;
  pointer_data.pan_x = base.pan_x;
  pointer_data.pan_y = base.pan_y;
  pointer_data.pan_delta_x = 0.0;
  pointer_data.pan_delta_y = 0.0;
  pointer_data.scale = base.scale;
  pointer_data.rotation = base.rotation;

  pointer_data.pressure = base.pressure;
  pointer_data.pressure_min = base.pressure_min;
  pointer_data.pressure_max = base.pressure_max;
  pointer_data.radius_major = event.radius_major;
  pointer_data.radius_min = event.radius_min;
  pointer_data.radius_max = event.radius_max;
  pointer_data.tilt = event.tilt;
  pointer_data.orientation = event.orientation;

  return pointer_data;
}

std::unique_ptr<PointerDataPacket> ConvertIOSPointerEventsToPointerDataPacket(
    const FlutterIOSPointerEvent* events,
    size_t count) {
  FML_DCHECK(events != nullptr || count == 0);
  auto packet = std::make_unique<PointerDataPacket>(count);
  for (size_t i = 0; i < count; ++i) {
    packet->SetPointerData(i, ConvertIOSPointerEventToPointerData(events[i]));
  }
  return packet;
}

}  // namespace flutter
