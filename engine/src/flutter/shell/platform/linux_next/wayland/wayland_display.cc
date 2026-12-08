// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/wayland/wayland_display.h"

#include <sys/mman.h>
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cstring>
#include <utility>

#include "flutter/fml/logging.h"
#include "flutter/shell/platform/linux_next/wayland/wayland_window.h"

namespace flutter {

namespace {

// Minimum version of wl_compositor required, for wl_surface.damage_buffer.
constexpr uint32_t kMinCompositorVersion = 4;

// The highest versions of each interface the listeners handle. These must be
// explicit, as binding a newer version would cause the compositor to send
// events the listeners don't handle.
constexpr uint32_t kMaxCompositorVersion = 6;
constexpr uint32_t kMaxWmBaseVersion = 1;
constexpr uint32_t kMaxShmVersion = 1;
constexpr uint32_t kMaxDmabufVersion = 4;
constexpr uint32_t kMaxViewporterVersion = 1;
constexpr uint32_t kMaxFractionalScaleManagerVersion = 1;
constexpr uint32_t kMaxOutputVersion = 3;
constexpr uint32_t kMaxSeatVersion = 5;
constexpr uint32_t kMaxCursorShapeManagerVersion = 1;

// Minimum version of zwp_linux_dmabuf_v1 used, for modifier support.
constexpr uint32_t kMinDmabufVersion = 3;

// First version of zwp_linux_dmabuf_v1 that supports feedback.
constexpr uint32_t kDmabufFeedbackVersion = 4;

template <typename T>
WaylandObject<T> Bind(wl_registry* registry,
                      uint32_t name,
                      const wl_interface* interface,
                      uint32_t server_version,
                      uint32_t max_version) {
  return WaylandObject<T>(static_cast<T*>(wl_registry_bind(
      registry, name, interface, std::min(server_version, max_version))));
}

}  // namespace

const wl_registry_listener WaylandDisplay::kRegistryListener = {
    .global = RegistryGlobal,
    .global_remove = RegistryGlobalRemove,
};

const xdg_wm_base_listener WaylandDisplay::kWmBaseListener = {
    .ping = WmBasePing,
};

const zwp_linux_dmabuf_v1_listener WaylandDisplay::kDmabufListener = {
    .format = DmabufFormat,
    .modifier = DmabufModifier,
};

const zwp_linux_dmabuf_feedback_v1_listener WaylandDisplay::kFeedbackListener =
    {
        .done = FeedbackDone,
        .format_table = FeedbackFormatTable,
        .main_device = FeedbackMainDevice,
        .tranche_done = FeedbackTrancheDone,
        .tranche_target_device = FeedbackTrancheTargetDevice,
        .tranche_formats = FeedbackTrancheFormats,
        .tranche_flags = FeedbackTrancheFlags,
};

std::unique_ptr<WaylandDisplay> WaylandDisplay::Create(
    EventLoop* event_loop,
    FlutterLinuxResult* result) {
  WlDisplay display(wl_display_connect(nullptr));
  if (display == nullptr) {
    FML_LOG(ERROR) << "Failed to connect to Wayland compositor: "
                   << strerror(errno);
    *result = kFlutterLinuxResultNoDisplay;
    return nullptr;
  }

  std::unique_ptr<WaylandDisplay> wayland_display(
      new WaylandDisplay(std::move(display), event_loop));
  *result = wayland_display->Initialize();
  if (*result != kFlutterLinuxResultSuccess) {
    return nullptr;
  }
  return wayland_display;
}

WaylandDisplay::WaylandDisplay(WlDisplay display, EventLoop* event_loop)
    : event_loop_(event_loop), display_(std::move(display)) {}

WaylandDisplay::~WaylandDisplay() {
  event_loop_->RemoveSource(this);
  if (read_prepared_) {
    wl_display_cancel_read(display_.get());
  }
}

FlutterLinuxResult WaylandDisplay::Initialize() {
  registry_.reset(wl_display_get_registry(display_.get()));
  wl_registry_add_listener(registry_.get(), &kRegistryListener, this);
  if (wl_display_roundtrip(display_.get()) < 0) {
    FML_LOG(ERROR) << "Failed to get Wayland globals";
    return kFlutterLinuxResultFailed;
  }

  if (compositor_ == nullptr) {
    FML_LOG(ERROR) << "Wayland compositor does not support wl_compositor v"
                   << kMinCompositorVersion;
    return kFlutterLinuxResultUnsupportedDisplay;
  }
  if (wm_base_ == nullptr) {
    FML_LOG(ERROR) << "Wayland compositor does not support xdg_wm_base";
    return kFlutterLinuxResultUnsupportedDisplay;
  }
  if (shm_ == nullptr) {
    FML_LOG(ERROR) << "Wayland compositor does not support wl_shm";
    return kFlutterLinuxResultUnsupportedDisplay;
  }

  // A second roundtrip receives the formats that can be shared as dmabufs.
  if (dmabuf_ != nullptr) {
    ZwpLinuxDmabufFeedbackV1 feedback;
    if (zwp_linux_dmabuf_v1_get_version(dmabuf_.get()) >=
        kDmabufFeedbackVersion) {
      feedback.reset(zwp_linux_dmabuf_v1_get_default_feedback(dmabuf_.get()));
      zwp_linux_dmabuf_feedback_v1_add_listener(feedback.get(),
                                                &kFeedbackListener, this);
    } else {
      zwp_linux_dmabuf_v1_add_listener(dmabuf_.get(), &kDmabufListener, this);
    }
    int roundtrip_result = wl_display_roundtrip(display_.get());
    feedback.reset();
    format_table_.clear();
    if (roundtrip_result < 0) {
      FML_LOG(ERROR) << "Failed to get Wayland buffer formats";
      return kFlutterLinuxResultFailed;
    }
  }

  event_loop_->AddSource(this);
  return kFlutterLinuxResultSuccess;
}

std::vector<uint64_t> WaylandDisplay::GetModifiers(uint32_t format) const {
  auto it = modifiers_.find(format);
  if (it == modifiers_.end()) {
    return {};
  }
  return it->second;
}

std::unique_ptr<Window> WaylandDisplay::CreateWindow(
    Window::Delegate* delegate,
    const Window::Params& params) {
  return WaylandWindow::Create(this, delegate, params);
}

int WaylandDisplay::GetFd() const {
  return wl_display_get_fd(display_.get());
}

void WaylandDisplay::Prepare() {
  if (failed_) {
    return;
  }

  // Events can't be read until everything already queued is dispatched.
  while (wl_display_prepare_read(display_.get()) != 0) {
    if (wl_display_dispatch_pending(display_.get()) < 0) {
      HandleError();
      return;
    }
  }
  read_prepared_ = true;

  // Send any requests made since the last iteration. If the socket buffer is
  // full the remainder is sent on the next iteration.
  if (wl_display_flush(display_.get()) < 0 && errno != EAGAIN) {
    HandleError();
  }
}

void WaylandDisplay::Dispatch(bool readable) {
  if (read_prepared_) {
    read_prepared_ = false;
    if (readable) {
      if (wl_display_read_events(display_.get()) < 0) {
        HandleError();
        return;
      }
    } else {
      wl_display_cancel_read(display_.get());
    }
  }

  if (failed_) {
    return;
  }
  if (wl_display_dispatch_pending(display_.get()) < 0) {
    HandleError();
  }
}

void WaylandDisplay::HandleError() {
  if (read_prepared_) {
    wl_display_cancel_read(display_.get());
    read_prepared_ = false;
  }
  if (failed_) {
    return;
  }
  failed_ = true;

  int error = wl_display_get_error(display_.get());
  FML_LOG(ERROR) << "Lost connection to Wayland compositor: "
                 << strerror(error != 0 ? error : errno);
  if (error_callback_) {
    error_callback_();
  }
}

void WaylandDisplay::RegistryGlobal(void* data,
                                    wl_registry* registry,
                                    uint32_t name,
                                    const char* interface,
                                    uint32_t version) {
  auto* self = static_cast<WaylandDisplay*>(data);
  if (strcmp(interface, wl_compositor_interface.name) == 0) {
    if (version >= kMinCompositorVersion) {
      self->compositor_ =
          Bind<wl_compositor>(registry, name, &wl_compositor_interface, version,
                              kMaxCompositorVersion);
    }
  } else if (strcmp(interface, xdg_wm_base_interface.name) == 0) {
    self->wm_base_ = Bind<xdg_wm_base>(registry, name, &xdg_wm_base_interface,
                                       version, kMaxWmBaseVersion);
    xdg_wm_base_add_listener(self->wm_base_.get(), &kWmBaseListener, self);
  } else if (strcmp(interface, wl_shm_interface.name) == 0) {
    self->shm_ = Bind<wl_shm>(registry, name, &wl_shm_interface, version,
                              kMaxShmVersion);
  } else if (strcmp(interface, zwp_linux_dmabuf_v1_interface.name) == 0) {
    if (version >= kMinDmabufVersion) {
      self->dmabuf_ = Bind<zwp_linux_dmabuf_v1>(registry, name,
                                                &zwp_linux_dmabuf_v1_interface,
                                                version, kMaxDmabufVersion);
    }
  } else if (strcmp(interface, wl_seat_interface.name) == 0) {
    // Only the first seat is used, which covers almost all systems.
    if (!self->seat_) {
      self->seat_name_ = name;
      self->seat_ = std::make_unique<WaylandSeat>(
          self, Bind<wl_seat>(registry, name, &wl_seat_interface, version,
                              kMaxSeatVersion));
    }
  } else if (strcmp(interface, wl_output_interface.name) == 0) {
    self->AddOutput(name, version);
  } else if (strcmp(interface, wp_viewporter_interface.name) == 0) {
    self->viewporter_ =
        Bind<wp_viewporter>(registry, name, &wp_viewporter_interface, version,
                            kMaxViewporterVersion);
  } else if (strcmp(interface, wp_fractional_scale_manager_v1_interface.name) ==
             0) {
    self->fractional_scale_manager_ = Bind<wp_fractional_scale_manager_v1>(
        registry, name, &wp_fractional_scale_manager_v1_interface, version,
        kMaxFractionalScaleManagerVersion);
  } else if (strcmp(interface, wp_cursor_shape_manager_v1_interface.name) ==
             0) {
    self->cursor_shape_manager_ = Bind<wp_cursor_shape_manager_v1>(
        registry, name, &wp_cursor_shape_manager_v1_interface, version,
        kMaxCursorShapeManagerVersion);
  }
}

void WaylandDisplay::RegistryGlobalRemove(void* data,
                                          wl_registry* registry,
                                          uint32_t name) {
  auto* self = static_cast<WaylandDisplay*>(data);
  if (self->seat_ && name == self->seat_name_) {
    self->seat_.reset();
  }
  if (self->outputs_.erase(name) > 0) {
    self->NotifyOutputsChanged();
  }
}

void WaylandDisplay::AddOutput(uint32_t name, uint32_t version) {
  WlOutput output = Bind<wl_output>(registry_.get(), name, &wl_output_interface,
                                    version, kMaxOutputVersion);
  outputs_[name] = std::make_unique<WaylandOutput>(
      name, std::move(output), [this]() { NotifyOutputsChanged(); });
}

void WaylandDisplay::NotifyOutputsChanged() {
  // Observers may remove themselves in response.
  std::vector<OutputObserver*> observers = output_observers_;
  for (OutputObserver* observer : observers) {
    observer->OnOutputsChanged();
  }
}

WaylandOutput* WaylandDisplay::FindOutput(const wl_output* output) const {
  for (const auto& [id, o] : outputs_) {
    if (o->output() == output) {
      return o.get();
    }
  }
  return nullptr;
}

WaylandOutput* WaylandDisplay::GetOutput(uint32_t id) const {
  auto it = outputs_.find(id);
  return it != outputs_.end() ? it->second.get() : nullptr;
}

void WaylandDisplay::AddOutputObserver(OutputObserver* observer) {
  output_observers_.push_back(observer);
}

void WaylandDisplay::RemoveOutputObserver(OutputObserver* observer) {
  output_observers_.erase(
      std::remove(output_observers_.begin(), output_observers_.end(), observer),
      output_observers_.end());
}

void WaylandDisplay::WmBasePing(void* data,
                                xdg_wm_base* wm_base,
                                uint32_t serial) {
  xdg_wm_base_pong(wm_base, serial);
}

void WaylandDisplay::AddModifier(uint32_t format, uint64_t modifier) {
  std::vector<uint64_t>& modifiers = modifiers_[format];
  if (std::find(modifiers.begin(), modifiers.end(), modifier) ==
      modifiers.end()) {
    modifiers.push_back(modifier);
  }
}

void WaylandDisplay::DmabufFormat(void* data,
                                  zwp_linux_dmabuf_v1* dmabuf,
                                  uint32_t format) {
  // Deprecated, modifier events are sent for every format.
}

void WaylandDisplay::DmabufModifier(void* data,
                                    zwp_linux_dmabuf_v1* dmabuf,
                                    uint32_t format,
                                    uint32_t modifier_hi,
                                    uint32_t modifier_lo) {
  static_cast<WaylandDisplay*>(data)->AddModifier(
      format, (static_cast<uint64_t>(modifier_hi) << 32) | modifier_lo);
}

void WaylandDisplay::FeedbackDone(void* data,
                                  zwp_linux_dmabuf_feedback_v1* feedback) {}

void WaylandDisplay::FeedbackFormatTable(void* data,
                                         zwp_linux_dmabuf_feedback_v1* feedback,
                                         int32_t fd,
                                         uint32_t size) {
  auto* self = static_cast<WaylandDisplay*>(data);
  self->format_table_.clear();
  void* table = mmap(nullptr, size, PROT_READ, MAP_PRIVATE, fd, 0);
  close(fd);
  if (table == MAP_FAILED) {
    FML_LOG(ERROR) << "Failed to map dmabuf format table: " << strerror(errno);
    return;
  }
  auto* entries = static_cast<const FormatTableEntry*>(table);
  self->format_table_.assign(entries,
                             entries + size / sizeof(FormatTableEntry));
  munmap(table, size);
}

void WaylandDisplay::FeedbackMainDevice(void* data,
                                        zwp_linux_dmabuf_feedback_v1* feedback,
                                        wl_array* device) {
  dev_t dev;
  if (device->size != sizeof(dev)) {
    return;
  }
  memcpy(&dev, device->data, sizeof(dev));
  static_cast<WaylandDisplay*>(data)->main_device_ = dev;
}

void WaylandDisplay::FeedbackTrancheDone(
    void* data,
    zwp_linux_dmabuf_feedback_v1* feedback) {}

void WaylandDisplay::FeedbackTrancheTargetDevice(
    void* data,
    zwp_linux_dmabuf_feedback_v1* feedback,
    wl_array* device) {}

void WaylandDisplay::FeedbackTrancheFormats(
    void* data,
    zwp_linux_dmabuf_feedback_v1* feedback,
    wl_array* indices) {
  auto* self = static_cast<WaylandDisplay*>(data);
  const auto* index = static_cast<const uint16_t*>(indices->data);
  size_t n_indices = indices->size / sizeof(uint16_t);
  for (size_t i = 0; i < n_indices; i++) {
    if (index[i] < self->format_table_.size()) {
      const FormatTableEntry& entry = self->format_table_[index[i]];
      self->AddModifier(entry.format, entry.modifier);
    }
  }
}

void WaylandDisplay::FeedbackTrancheFlags(
    void* data,
    zwp_linux_dmabuf_feedback_v1* feedback,
    uint32_t flags) {}

}  // namespace flutter
