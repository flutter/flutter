// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_IOS_POINTER_EVENT_CONVERSION_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_IOS_POINTER_EVENT_CONVERSION_H_

#include <cstddef>
#include <memory>

#include "flutter/lib/ui/window/pointer_data.h"
#include "flutter/lib/ui/window/pointer_data_packet.h"
#include "flutter/shell/platform/darwin/ios/framework/Source/FlutterIOSPointerEvent.h"

namespace flutter {

/// Converts a single `FlutterIOSPointerEvent` into an engine `PointerData`.
PointerData ConvertIOSPointerEventToPointerData(
    const FlutterIOSPointerEvent& event);

/// Converts an array of `count` `FlutterIOSPointerEvent`s into a
/// `PointerDataPacket`.
std::unique_ptr<PointerDataPacket> ConvertIOSPointerEventsToPointerDataPacket(
    const FlutterIOSPointerEvent* events,
    size_t count);

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_POINTER_EVENT_CONVERSION_H_
