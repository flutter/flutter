// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_OUTPUT_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_OUTPUT_H_

#include <cstdint>
#include <functional>

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/linux_next/wayland/wayland_object.h"

namespace flutter {

// A display connected to the compositor.
//
// The properties are updated atomically, and |changed_callback| is called
// once all the properties of a change have been received.
class WaylandOutput {
 public:
  // Takes ownership of |output|, which is the global with registry name |id|.
  WaylandOutput(uint32_t id,
                WlOutput output,
                std::function<void()> changed_callback);

  // The registry name of the output, which is unique for the lifetime of the
  // connection.
  uint32_t id() const { return id_; }

  wl_output* output() const { return output_.get(); }

  // True once the compositor has sent all the properties of the output.
  bool ready() const { return ready_; }

  // The integer scale the compositor prefers buffers to be drawn at.
  int32_t scale() const { return scale_; }

 private:
  static void Geometry(void* data,
                       wl_output* output,
                       int32_t x,
                       int32_t y,
                       int32_t physical_width,
                       int32_t physical_height,
                       int32_t subpixel,
                       const char* make,
                       const char* model,
                       int32_t transform);
  static void Mode(void* data,
                   wl_output* output,
                   uint32_t flags,
                   int32_t width,
                   int32_t height,
                   int32_t refresh);
  static void Done(void* data, wl_output* output);
  static void Scale(void* data, wl_output* output, int32_t factor);

  static const wl_output_listener kOutputListener;

  uint32_t id_;
  WlOutput output_;
  std::function<void()> changed_callback_;

  bool ready_ = false;
  int32_t scale_ = 1;

  // The scale received since the last done event.
  int32_t pending_scale_ = 1;

  FML_DISALLOW_COPY_AND_ASSIGN(WaylandOutput);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_OUTPUT_H_
