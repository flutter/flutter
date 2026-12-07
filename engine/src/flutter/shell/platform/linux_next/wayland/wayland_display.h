// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_DISPLAY_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_DISPLAY_H_

#include <functional>
#include <memory>

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/linux_next/event_loop.h"
#include "flutter/shell/platform/linux_next/public/flutter_linux_result.h"
#include "flutter/shell/platform/linux_next/wayland/wayland_object.h"
#include "flutter/shell/platform/linux_next/window.h"

namespace flutter {

// A connection to a Wayland compositor.
//
// Events from the compositor are dispatched by |event_loop|, which must
// outlive this object.
class WaylandDisplay : public EventLoop::Source {
 public:
  // Connects to the compositor. Returns nullptr if there is no compositor or
  // it doesn't support the required protocols. Sets |result| to the result.
  static std::unique_ptr<WaylandDisplay> Create(EventLoop* event_loop,
                                                FlutterLinuxResult* result);

  ~WaylandDisplay() override;

  wl_display* display() const { return display_.get(); }
  wl_compositor* compositor() const { return compositor_.get(); }
  wl_shm* shm() const { return shm_.get(); }
  xdg_wm_base* wm_base() const { return wm_base_.get(); }

  // Creates a top-level window. |delegate| must outlive the window.
  std::unique_ptr<Window> CreateWindow(Window::Delegate* delegate,
                                       const Window::Params& params);

  // Sets |callback| to be called if the connection to the compositor is lost.
  void SetErrorCallback(std::function<void()> callback) {
    error_callback_ = std::move(callback);
  }

  // |EventLoop::Source|
  int GetFd() const override;

  // |EventLoop::Source|
  void Prepare() override;

  // |EventLoop::Source|
  void Dispatch(bool readable) override;

 private:
  WaylandDisplay(WlDisplay display, EventLoop* event_loop);

  FlutterLinuxResult Initialize();

  // Stops processing events after a protocol or connection error.
  void HandleError();

  static void RegistryGlobal(void* data,
                             wl_registry* registry,
                             uint32_t name,
                             const char* interface,
                             uint32_t version);
  static void RegistryGlobalRemove(void* data,
                                   wl_registry* registry,
                                   uint32_t name);
  static void WmBasePing(void* data, xdg_wm_base* wm_base, uint32_t serial);

  static const wl_registry_listener kRegistryListener;
  static const xdg_wm_base_listener kWmBaseListener;

  EventLoop* event_loop_;

  // The display must be declared first so it's disconnected last.
  WlDisplay display_;
  WlRegistry registry_;
  WlCompositor compositor_;
  WlShm shm_;
  XdgWmBase wm_base_;

  // True between preparing to read events and reading or cancelling.
  bool read_prepared_ = false;

  // True once the connection has failed.
  bool failed_ = false;

  std::function<void()> error_callback_;

  FML_DISALLOW_COPY_AND_ASSIGN(WaylandDisplay);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_DISPLAY_H_
