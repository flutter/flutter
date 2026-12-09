// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_WINDOW_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_WINDOW_H_

#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/linux_next/wayland/wayland_display.h"
#include "flutter/shell/platform/linux_next/wayland/wayland_object.h"
#include "flutter/shell/platform/linux_next/window.h"

namespace flutter {

// A top level window on a Wayland compositor.
//
// Must be used on the thread that dispatches |display|'s events, except for
// Present, which is called on the raster thread.
class WaylandWindow : public Window, public WaylandDisplay::OutputObserver {
 public:
  // Creates a window. This blocks until the compositor has configured the
  // window, without dispatching events for other windows. |display| and
  // |delegate| must outlive the window. Returns nullptr on failure.
  static std::unique_ptr<WaylandWindow> Create(WaylandDisplay* display,
                                               Delegate* delegate,
                                               const Params& params);

  ~WaylandWindow() override;

  // |Window|
  int width() const override { return width_; }
  int height() const override { return height_; }
  double scale() const override { return scale_; }
  void SetTitle(const std::string& title) override;
  void SetInputHandler(InputHandler* handler) override;
  void SetKeyboardHandler(KeyboardHandler* handler) override;
  void SetCursor(uint32_t shape) override;
  void Present(RenderBuffer* buffer) override;

  // |WaylandDisplay::OutputObserver|
  void OnOutputsChanged() override;

 private:
  WaylandWindow(WaylandDisplay* display, Delegate* delegate);

  bool Initialize(const Params& params);

  // Changes the scale, and reconfigures the window if it has changed.
  void SetScale(double scale);

  // Updates the scale from the integer scales the compositor provides, if it
  // doesn't support fractional scaling.
  void UpdateIntegerScale();

  static void SurfaceEnter(void* data, wl_surface* surface, wl_output* output);
  static void SurfaceLeave(void* data, wl_surface* surface, wl_output* output);
  static void SurfacePreferredBufferScale(void* data,
                                          wl_surface* surface,
                                          int32_t factor);
  static void SurfacePreferredBufferTransform(void* data,
                                              wl_surface* surface,
                                              uint32_t transform);
  static void XdgSurfaceConfigure(void* data,
                                  xdg_surface* xdg_surface,
                                  uint32_t serial);
  static void XdgToplevelConfigure(void* data,
                                   xdg_toplevel* xdg_toplevel,
                                   int32_t width,
                                   int32_t height,
                                   wl_array* states);
  static void XdgToplevelClose(void* data, xdg_toplevel* xdg_toplevel);
  static void FractionalScalePreferredScale(
      void* data,
      wp_fractional_scale_v1* fractional_scale,
      uint32_t scale);

  static const wl_surface_listener kSurfaceListener;
  static const xdg_surface_listener kXdgSurfaceListener;
  static const xdg_toplevel_listener kXdgToplevelListener;
  static const wp_fractional_scale_v1_listener kFractionalScaleListener;

  WaylandDisplay* display_;
  Delegate* delegate_;
  // Declared in order of creation, so they're destroyed in reverse.
  WlSurface surface_;
  // Only present if the compositor supports viewports, which are required
  // to show buffers at scales other than 1.
  WpViewport viewport_;
  // Only present if the compositor supports fractional scaling.
  WpFractionalScaleV1 fractional_scale_;
  XdgSurface xdg_surface_;
  XdgToplevel xdg_toplevel_;

  // Held while changing and committing the surface, which is done on both
  // the platform and raster threads.
  std::mutex surface_mutex_;

  // Read on the raster thread to size frames.
  std::atomic<int> width_ = 0;
  std::atomic<int> height_ = 0;
  std::atomic<double> scale_ = 1.0;

  // The registry names of the outputs the surface is shown on.
  std::vector<uint32_t> entered_outputs_;

  // The scale from wl_surface.preferred_buffer_scale, or zero if the
  // compositor hasn't sent it.
  int32_t preferred_buffer_scale_ = 0;

  // The size from the last toplevel configure event, applied when the
  // surface configure event completes the sequence.
  int pending_width_ = 0;
  int pending_height_ = 0;

  // True once the compositor has sent the first configure event. Buffers
  // can't be attached before then.
  bool configured_ = false;

  FML_DISALLOW_COPY_AND_ASSIGN(WaylandWindow);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_WINDOW_H_
