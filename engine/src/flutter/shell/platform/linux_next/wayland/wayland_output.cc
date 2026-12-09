// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/wayland/wayland_output.h"

namespace flutter {

const wl_output_listener WaylandOutput::kOutputListener = {
    .geometry = Geometry,
    .mode = Mode,
    .done = Done,
    .scale = Scale,
};

WaylandOutput::WaylandOutput(uint32_t id,
                             WlOutput output,
                             std::function<void()> changed_callback)
    : id_(id),
      output_(std::move(output)),
      changed_callback_(std::move(changed_callback)) {
  wl_output_add_listener(output_.get(), &kOutputListener, this);
}

void WaylandOutput::Geometry(void* data,
                             wl_output* output,
                             int32_t x,
                             int32_t y,
                             int32_t physical_width,
                             int32_t physical_height,
                             int32_t subpixel,
                             const char* make,
                             const char* model,
                             int32_t transform) {}

void WaylandOutput::Mode(void* data,
                         wl_output* output,
                         uint32_t flags,
                         int32_t width,
                         int32_t height,
                         int32_t refresh) {}

void WaylandOutput::Done(void* data, wl_output* output) {
  auto* self = static_cast<WaylandOutput*>(data);
  bool changed = !self->ready_ || self->pending_scale_ != self->scale_;
  self->ready_ = true;
  self->scale_ = self->pending_scale_;
  if (changed) {
    self->changed_callback_();
  }
}

void WaylandOutput::Scale(void* data, wl_output* output, int32_t factor) {
  static_cast<WaylandOutput*>(data)->pending_scale_ = factor > 0 ? factor : 1;
}

}  // namespace flutter
