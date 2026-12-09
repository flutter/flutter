// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/wayland/wayland_window.h"

#include <algorithm>
#include <cmath>
#include <initializer_list>

#include "flutter/fml/logging.h"
#include "flutter/shell/platform/linux_next/render_buffer.h"

namespace flutter {

namespace {

// The fractional scale protocol expresses scales in 120ths.
constexpr double kFractionalScaleDenominator = 120.0;

}  // namespace

const wl_surface_listener WaylandWindow::kSurfaceListener = {
    .enter = SurfaceEnter,
    .leave = SurfaceLeave,
    .preferred_buffer_scale = SurfacePreferredBufferScale,
    .preferred_buffer_transform = SurfacePreferredBufferTransform,
};

const xdg_surface_listener WaylandWindow::kXdgSurfaceListener = {
    .configure = XdgSurfaceConfigure,
};

const xdg_toplevel_listener WaylandWindow::kXdgToplevelListener = {
    .configure = XdgToplevelConfigure,
    .close = XdgToplevelClose,
};

const wp_fractional_scale_v1_listener WaylandWindow::kFractionalScaleListener =
    {
        .preferred_scale = FractionalScalePreferredScale,
};

std::unique_ptr<WaylandWindow> WaylandWindow::Create(WaylandDisplay* display,
                                                     Delegate* delegate,
                                                     const Params& params) {
  std::unique_ptr<WaylandWindow> window(new WaylandWindow(display, delegate));
  if (!window->Initialize(params)) {
    return nullptr;
  }
  return window;
}

WaylandWindow::WaylandWindow(WaylandDisplay* display, Delegate* delegate)
    : display_(display), delegate_(delegate) {
  display_->AddOutputObserver(this);
}

WaylandWindow::~WaylandWindow() {
  display_->RemoveOutputObserver(this);
  SetInputHandler(nullptr);
  SetKeyboardHandler(nullptr);
}

bool WaylandWindow::Initialize(const Params& params) {
  width_ = std::max(params.width, 1);
  height_ = std::max(params.height, 1);

  // The objects are created on a private queue until the window is
  // configured, so waiting for the configure doesn't dispatch events for
  // other windows. This may be called from Dart code, which shouldn't be
  // re-entered by events.
  wl_display* wl_display = display_->display();
  WlEventQueue queue(wl_display_create_queue(wl_display));
  auto create_wrapper = [queue = queue.get()](auto* proxy) {
    auto* wrapper =
        static_cast<decltype(proxy)>(wl_proxy_create_wrapper(proxy));
    wl_proxy_set_queue(reinterpret_cast<wl_proxy*>(wrapper), queue);
    return wrapper;
  };

  wl_compositor* compositor = create_wrapper(display_->compositor());
  surface_.reset(wl_compositor_create_surface(compositor));
  wl_proxy_wrapper_destroy(compositor);
  wl_surface_add_listener(surface_.get(), &kSurfaceListener, this);

  // Scaled content is drawn at the physical size, and the viewport scales it
  // to the logical size.
  if (display_->viewporter() != nullptr) {
    viewport_.reset(
        wp_viewporter_get_viewport(display_->viewporter(), surface_.get()));
    if (display_->fractional_scale_manager() != nullptr) {
      wp_fractional_scale_manager_v1* manager =
          create_wrapper(display_->fractional_scale_manager());
      fractional_scale_.reset(
          wp_fractional_scale_manager_v1_get_fractional_scale(manager,
                                                              surface_.get()));
      wl_proxy_wrapper_destroy(manager);
      wp_fractional_scale_v1_add_listener(fractional_scale_.get(),
                                          &kFractionalScaleListener, this);
    }
  }

  // OpenGL renders the bottom row first, so the compositor is asked to flip
  // the buffers vertically rather than doing an extra copy.
  wl_surface_set_buffer_transform(surface_.get(),
                                  WL_OUTPUT_TRANSFORM_FLIPPED_180);

  xdg_wm_base* wm_base = create_wrapper(display_->wm_base());
  xdg_surface_.reset(xdg_wm_base_get_xdg_surface(wm_base, surface_.get()));
  wl_proxy_wrapper_destroy(wm_base);
  xdg_surface_add_listener(xdg_surface_.get(), &kXdgSurfaceListener, this);
  xdg_toplevel_.reset(xdg_surface_get_toplevel(xdg_surface_.get()));
  xdg_toplevel_add_listener(xdg_toplevel_.get(), &kXdgToplevelListener, this);
  if (!params.application_id.empty()) {
    xdg_toplevel_set_app_id(xdg_toplevel_.get(), params.application_id.c_str());
  }

  // Commit without a buffer to have the compositor configure the window.
  wl_surface_commit(surface_.get());
  bool failed = false;
  while (!configured_) {
    if (wl_display_roundtrip_queue(wl_display, queue.get()) < 0) {
      FML_LOG(ERROR) << "Failed to configure window";
      failed = true;
      break;
    }
  }

  // Move the objects to the default queue, and handle any events that
  // arrived after the configure.
  for (void* proxy :
       std::initializer_list<void*>{surface_.get(), fractional_scale_.get(),
                                    xdg_surface_.get(), xdg_toplevel_.get()}) {
    if (proxy != nullptr) {
      wl_proxy_set_queue(static_cast<wl_proxy*>(proxy), nullptr);
    }
  }
  wl_display_dispatch_queue_pending(wl_display, queue.get());

  return !failed;
}

void WaylandWindow::SetTitle(const std::string& title) {
  xdg_toplevel_set_title(xdg_toplevel_.get(), title.c_str());
}

void WaylandWindow::SetInputHandler(InputHandler* handler) {
  if (surface_ && display_->seat() != nullptr) {
    display_->seat()->SetInputHandler(surface_.get(), handler);
  }
}

void WaylandWindow::SetKeyboardHandler(KeyboardHandler* handler) {
  if (surface_ && display_->seat() != nullptr) {
    display_->seat()->SetKeyboardHandler(surface_.get(), handler);
  }
}

void WaylandWindow::SetCursor(uint32_t shape) {
  WaylandSeat* seat = display_->seat();
  if (seat != nullptr && seat->pointer_focus() == surface_.get()) {
    seat->SetCursor(shape);
  }
}

void WaylandWindow::Present(RenderBuffer* buffer) {
  std::lock_guard<std::mutex> lock(surface_mutex_);
  wl_surface_attach(surface_.get(), buffer->buffer(), 0, 0);
  wl_surface_damage_buffer(surface_.get(), 0, 0, buffer->width(),
                           buffer->height());
  if (viewport_) {
    // Show the buffer at the logical size it was drawn for, assuming it was
    // drawn at the current scale.
    double scale = scale_;
    wp_viewport_set_destination(
        viewport_.get(),
        std::max(static_cast<int>(std::round(buffer->width() / scale)), 1),
        std::max(static_cast<int>(std::round(buffer->height() / scale)), 1));
  }
  wl_surface_commit(surface_.get());
  wl_display_flush(display_->display());
}

void WaylandWindow::SetScale(double scale) {
  if (scale == scale_) {
    return;
  }
  scale_ = scale;

  // The first configure reports the initial scale.
  if (configured_) {
    delegate_->OnWindowConfigure();
  }
}

void WaylandWindow::UpdateIntegerScale() {
  // Fractional scales are more precise, and scales other than 1 can only be
  // shown with a viewport.
  if (fractional_scale_ || !viewport_) {
    return;
  }

  if (preferred_buffer_scale_ > 0) {
    SetScale(preferred_buffer_scale_);
    return;
  }

  // Older compositors don't say which scale they prefer, so draw at the
  // highest scale of the outputs the window is on to be sharp on all of them.
  int32_t scale = 0;
  for (uint32_t id : entered_outputs_) {
    WaylandOutput* output = display_->GetOutput(id);
    if (output != nullptr && output->ready()) {
      scale = std::max(scale, output->scale());
    }
  }
  if (scale > 0) {
    SetScale(scale);
  }
}

void WaylandWindow::OnOutputsChanged() {
  // Forget outputs that have been removed.
  entered_outputs_.erase(
      std::remove_if(
          entered_outputs_.begin(), entered_outputs_.end(),
          [this](uint32_t id) { return display_->GetOutput(id) == nullptr; }),
      entered_outputs_.end());
  UpdateIntegerScale();
}

void WaylandWindow::SurfaceEnter(void* data,
                                 wl_surface* surface,
                                 wl_output* output) {
  auto* self = static_cast<WaylandWindow*>(data);
  WaylandOutput* wayland_output = self->display_->FindOutput(output);
  if (wayland_output == nullptr) {
    return;
  }
  uint32_t id = wayland_output->id();
  if (std::find(self->entered_outputs_.begin(), self->entered_outputs_.end(),
                id) == self->entered_outputs_.end()) {
    self->entered_outputs_.push_back(id);
  }
  self->UpdateIntegerScale();
}

void WaylandWindow::SurfaceLeave(void* data,
                                 wl_surface* surface,
                                 wl_output* output) {
  auto* self = static_cast<WaylandWindow*>(data);
  WaylandOutput* wayland_output = self->display_->FindOutput(output);
  if (wayland_output == nullptr) {
    return;
  }
  self->entered_outputs_.erase(
      std::remove(self->entered_outputs_.begin(), self->entered_outputs_.end(),
                  wayland_output->id()),
      self->entered_outputs_.end());
  self->UpdateIntegerScale();
}

void WaylandWindow::SurfacePreferredBufferScale(void* data,
                                                wl_surface* surface,
                                                int32_t factor) {
  auto* self = static_cast<WaylandWindow*>(data);
  self->preferred_buffer_scale_ = factor;
  self->UpdateIntegerScale();
}

void WaylandWindow::SurfacePreferredBufferTransform(void* data,
                                                    wl_surface* surface,
                                                    uint32_t transform) {}

void WaylandWindow::XdgSurfaceConfigure(void* data,
                                        xdg_surface* xdg_surface,
                                        uint32_t serial) {
  auto* self = static_cast<WaylandWindow*>(data);
  {
    // The acknowledgement applies on the next commit, which may be on the
    // raster thread.
    std::lock_guard<std::mutex> lock(self->surface_mutex_);
    xdg_surface_ack_configure(xdg_surface, serial);
  }

  // A size of zero means the client chooses the size.
  bool resized = false;
  if (self->pending_width_ > 0 && self->pending_height_ > 0 &&
      (self->pending_width_ != self->width_ ||
       self->pending_height_ != self->height_)) {
    self->width_ = self->pending_width_;
    self->height_ = self->pending_height_;
    resized = true;
  }

  bool first_configure = !self->configured_;
  self->configured_ = true;

  if (resized || first_configure) {
    self->delegate_->OnWindowConfigure();
  }
}

void WaylandWindow::XdgToplevelConfigure(void* data,
                                         xdg_toplevel* xdg_toplevel,
                                         int32_t width,
                                         int32_t height,
                                         wl_array* states) {
  auto* self = static_cast<WaylandWindow*>(data);
  self->pending_width_ = width;
  self->pending_height_ = height;
}

void WaylandWindow::XdgToplevelClose(void* data, xdg_toplevel* xdg_toplevel) {
  static_cast<WaylandWindow*>(data)->delegate_->OnWindowClose();
}

void WaylandWindow::FractionalScalePreferredScale(
    void* data,
    wp_fractional_scale_v1* fractional_scale,
    uint32_t scale) {
  static_cast<WaylandWindow*>(data)->SetScale(scale /
                                              kFractionalScaleDenominator);
}

}  // namespace flutter
