// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_DISPLAY_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_DISPLAY_H_

#include <sys/types.h>

#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <vector>

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/linux_next/event_loop.h"
#include "flutter/shell/platform/linux_next/public/flutter_linux_result.h"
#include "flutter/shell/platform/linux_next/wayland/wayland_object.h"
#include "flutter/shell/platform/linux_next/wayland/wayland_output.h"
#include "flutter/shell/platform/linux_next/wayland/wayland_seat.h"
#include "flutter/shell/platform/linux_next/window.h"

namespace flutter {

// A connection to a Wayland compositor.
//
// Events from the compositor are dispatched by |event_loop|, which must
// outlive this object.
class WaylandDisplay : public EventLoop::Source {
 public:
  // Notified when outputs are added, removed or change.
  class OutputObserver {
   public:
    virtual ~OutputObserver() = default;

    virtual void OnOutputsChanged() = 0;
  };

  // Connects to the compositor. Returns nullptr if there is no compositor or
  // it doesn't support the required protocols. Sets |result| to the result.
  static std::unique_ptr<WaylandDisplay> Create(EventLoop* event_loop,
                                                FlutterLinuxResult* result);

  ~WaylandDisplay() override;

  wl_display* display() const { return display_.get(); }
  wl_compositor* compositor() const { return compositor_.get(); }
  wl_shm* shm() const { return shm_.get(); }
  xdg_wm_base* wm_base() const { return wm_base_.get(); }

  // The dmabuf interface, or nullptr if the compositor doesn't support
  // sharing buffers as dmabufs.
  zwp_linux_dmabuf_v1* dmabuf() const { return dmabuf_.get(); }

  // The interfaces for scaling surfaces, or nullptr if the compositor doesn't
  // support them.
  wp_viewporter* viewporter() const { return viewporter_.get(); }
  wp_fractional_scale_manager_v1* fractional_scale_manager() const {
    return fractional_scale_manager_.get();
  }

  // The interface for setting the cursor, or nullptr if the compositor
  // doesn't support cursor shapes.
  wp_cursor_shape_manager_v1* cursor_shape_manager() const {
    return cursor_shape_manager_.get();
  }

  // The user's input devices, or nullptr if there are none.
  WaylandSeat* seat() const { return seat_.get(); }

  // The device the compositor prefers buffers to be allocated on, if known.
  std::optional<dev_t> main_device() const { return main_device_; }

  // Returns the modifiers the compositor supports for dmabufs of |format|, a
  // DRM fourcc. Empty if the format isn't supported.
  std::vector<uint64_t> GetModifiers(uint32_t format) const;

  // Returns the output for |output|, or nullptr if it has been removed.
  WaylandOutput* FindOutput(const wl_output* output) const;

  // Returns the output with registry name |id|, or nullptr if it has been
  // removed.
  WaylandOutput* GetOutput(uint32_t id) const;

  // Adds or removes an observer of the outputs. Observers must be removed
  // before they are destroyed.
  void AddOutputObserver(OutputObserver* observer);
  void RemoveOutputObserver(OutputObserver* observer);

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

  // Binds the output global |name|.
  void AddOutput(uint32_t name, uint32_t version);

  void NotifyOutputsChanged();

  static void RegistryGlobal(void* data,
                             wl_registry* registry,
                             uint32_t name,
                             const char* interface,
                             uint32_t version);
  static void RegistryGlobalRemove(void* data,
                                   wl_registry* registry,
                                   uint32_t name);
  static void WmBasePing(void* data, xdg_wm_base* wm_base, uint32_t serial);

  // Records that the compositor supports dmabufs of |format| with |modifier|.
  void AddModifier(uint32_t format, uint64_t modifier);

  static void DmabufFormat(void* data,
                           zwp_linux_dmabuf_v1* dmabuf,
                           uint32_t format);
  static void DmabufModifier(void* data,
                             zwp_linux_dmabuf_v1* dmabuf,
                             uint32_t format,
                             uint32_t modifier_hi,
                             uint32_t modifier_lo);
  static void FeedbackDone(void* data, zwp_linux_dmabuf_feedback_v1* feedback);
  static void FeedbackFormatTable(void* data,
                                  zwp_linux_dmabuf_feedback_v1* feedback,
                                  int32_t fd,
                                  uint32_t size);
  static void FeedbackMainDevice(void* data,
                                 zwp_linux_dmabuf_feedback_v1* feedback,
                                 wl_array* device);
  static void FeedbackTrancheDone(void* data,
                                  zwp_linux_dmabuf_feedback_v1* feedback);
  static void FeedbackTrancheTargetDevice(
      void* data,
      zwp_linux_dmabuf_feedback_v1* feedback,
      wl_array* device);
  static void FeedbackTrancheFormats(void* data,
                                     zwp_linux_dmabuf_feedback_v1* feedback,
                                     wl_array* indices);
  static void FeedbackTrancheFlags(void* data,
                                   zwp_linux_dmabuf_feedback_v1* feedback,
                                   uint32_t flags);

  static const wl_registry_listener kRegistryListener;
  static const xdg_wm_base_listener kWmBaseListener;
  static const zwp_linux_dmabuf_v1_listener kDmabufListener;
  static const zwp_linux_dmabuf_feedback_v1_listener kFeedbackListener;

  // An entry in the dmabuf feedback format table.
  struct FormatTableEntry {
    uint32_t format;
    uint32_t padding;
    uint64_t modifier;
  };

  EventLoop* event_loop_;

  // The display must be declared first so it's disconnected last.
  WlDisplay display_;
  WlRegistry registry_;
  WlCompositor compositor_;
  WlShm shm_;
  XdgWmBase wm_base_;
  ZwpLinuxDmabufV1 dmabuf_;
  WpViewporter viewporter_;
  WpFractionalScaleManagerV1 fractional_scale_manager_;
  WpCursorShapeManagerV1 cursor_shape_manager_;

  // The outputs, by registry name.
  std::map<uint32_t, std::unique_ptr<WaylandOutput>> outputs_;
  std::vector<OutputObserver*> output_observers_;

  std::unique_ptr<WaylandSeat> seat_;
  uint32_t seat_name_ = 0;

  std::optional<dev_t> main_device_;

  // The format table from dmabuf feedback, only kept while it is received.
  std::vector<FormatTableEntry> format_table_;

  // The modifiers the compositor supports for each format.
  std::map<uint32_t, std::vector<uint64_t>> modifiers_;

  // True between preparing to read events and reading or cancelling.
  bool read_prepared_ = false;

  // True once the connection has failed.
  bool failed_ = false;

  std::function<void()> error_callback_;

  FML_DISALLOW_COPY_AND_ASSIGN(WaylandDisplay);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_WAYLAND_DISPLAY_H_
