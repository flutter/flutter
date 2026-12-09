// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/testing/fake_wayland_compositor.h"

#include <sys/eventfd.h>
#include <sys/socket.h>
#include <unistd.h>
#include <wayland-server-core.h>

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <cstring>
#include <sstream>

#include "flutter/fml/logging.h"
#include "flutter/shell/platform/linux_next/third_party/wayland_protocols/wayland-client-protocol.h"
#include "flutter/shell/platform/linux_next/third_party/wayland_protocols/xdg-shell-client-protocol.h"

namespace flutter::testing {

namespace {

constexpr char kWaylandSocket[] = "WAYLAND_SOCKET";

// Requests with these names are assumed to be destructors.
bool IsDestructor(const wl_message* message) {
  return strcmp(message->name, "destroy") == 0 ||
         strcmp(message->name, "release") == 0;
}

}  // namespace

struct FakeWaylandCompositor::Global {
  FakeWaylandCompositor* compositor;
  const wl_interface* interface;
  wl_global* global;
};

FakeWaylandCompositor::FakeWaylandCompositor() {
  display_ = wl_display_create();
  FML_CHECK(display_ != nullptr);
  event_loop_ = wl_display_get_event_loop(display_);

  wake_fd_.reset(eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK));
  FML_CHECK(wake_fd_.is_valid());
  wake_source_ = wl_event_loop_add_fd(event_loop_, wake_fd_.get(),
                                      WL_EVENT_READABLE, HandleWake, this);

  int fds[2];
  FML_CHECK(socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, fds) == 0);
  FML_CHECK(wl_client_create(display_, fds[0]) != nullptr);
  client_fd_ = fds[1];
  setenv(kWaylandSocket, std::to_string(client_fd_).c_str(), 1);

  AddGlobal(&wl_compositor_interface, 6);
  AddGlobal(&wl_shm_interface, 1);
  AddGlobal(&xdg_wm_base_interface, 1);

  thread_ = std::thread([this] { RunThread(); });
}

FakeWaylandCompositor::~FakeWaylandCompositor() {
  Run([this] { quit_ = true; });
  thread_.join();

  // The client didn't connect.
  if (getenv(kWaylandSocket) != nullptr) {
    unsetenv(kWaylandSocket);
    close(client_fd_);
  }

  wl_event_source_remove(wake_source_);
  wl_display_destroy(display_);
}

wl_global* FakeWaylandCompositor::AddGlobal(const wl_interface* interface,
                                            uint32_t version) {
  wl_global* result = nullptr;
  auto add = [&] {
    auto global = std::make_unique<Global>();
    global->compositor = this;
    global->interface = interface;
    global->global = wl_global_create(display_, interface, version,
                                      global.get(), BindGlobal);
    result = global->global;
    globals_.push_back(std::move(global));
  };
  if (thread_.joinable()) {
    Run(add);
  } else {
    add();
  }
  return result;
}

void FakeWaylandCompositor::RemoveGlobal(wl_global* global) {
  Run([&] {
    wl_global_destroy(global);
    globals_.erase(
        std::remove_if(globals_.begin(), globals_.end(),
                       [global](const auto& g) { return g->global == global; }),
        globals_.end());
  });
}

std::vector<wl_resource*> FakeWaylandCompositor::GetObjects(
    const std::string& interface) {
  std::vector<wl_resource*> result;
  Run([&] {
    for (const auto& [resource, object_interface] : objects_) {
      if (interface == object_interface->name) {
        result.push_back(resource);
      }
    }
  });
  return result;
}

wl_resource* FakeWaylandCompositor::GetObject(const std::string& interface) {
  std::vector<wl_resource*> objects = GetObjects(interface);
  return objects.empty() ? nullptr : objects.back();
}

std::vector<std::string> FakeWaylandCompositor::GetRequests(
    const std::string& interface) {
  std::vector<std::string> result;
  Run([&] { result = requests_[interface]; });
  return result;
}

void FakeWaylandCompositor::SendEvent(wl_resource* object,
                                      const std::string& event,
                                      std::vector<wl_argument> args) {
  Run([&] { SendEventOnThread(object, event, args.data()); });
}

uint32_t FakeWaylandCompositor::ConfigureToplevel(wl_resource* toplevel,
                                                  int32_t width,
                                                  int32_t height) {
  uint32_t serial = 0;
  Run([&] { serial = ConfigureToplevelOnThread(toplevel, width, height); });
  return serial;
}

uint32_t FakeWaylandCompositor::NextSerial() {
  uint32_t serial = 0;
  Run([&] { serial = wl_display_next_serial(display_); });
  return serial;
}

void FakeWaylandCompositor::Run(const std::function<void()>& task) {
  std::unique_lock<std::mutex> lock(task_mutex_);
  task_ = &task;
  uint64_t value = 1;
  FML_CHECK(write(wake_fd_.get(), &value, sizeof(value)) == sizeof(value));
  task_condition_.wait(lock, [this] { return task_ == nullptr; });
}

void FakeWaylandCompositor::RunThread() {
  while (!quit_) {
    wl_display_flush_clients(display_);
    wl_event_loop_dispatch(event_loop_, -1);
  }
}

wl_resource* FakeWaylandCompositor::CreateObject(wl_client* client,
                                                 const wl_interface* interface,
                                                 uint32_t version,
                                                 uint32_t id) {
  wl_resource* resource = wl_resource_create(client, interface, version, id);
  FML_CHECK(resource != nullptr);
  wl_resource_set_dispatcher(resource, DispatchRequest, this, this,
                             DestroyObject);
  objects_.emplace_back(resource, interface);
  return resource;
}

void FakeWaylandCompositor::HandleRequest(wl_resource* resource,
                                          const wl_message* message,
                                          wl_argument* args) {
  wl_client* client = wl_resource_get_client(resource);
  uint32_t version = wl_resource_get_version(resource);

  std::ostringstream text;
  text << message->name << "(";
  std::vector<wl_resource*> created;
  int i = 0;
  for (const char* c = message->signature; *c != '\0'; c++) {
    if (*c == '?' || isdigit(*c)) {
      continue;
    }
    if (i > 0) {
      text << ", ";
    }
    switch (*c) {
      case 'i':
        text << args[i].i;
        break;
      case 'u':
        text << args[i].u;
        break;
      case 'f':
        text << wl_fixed_to_double(args[i].f);
        break;
      case 's':
        if (args[i].s == nullptr) {
          text << "null";
        } else {
          text << '"' << args[i].s << '"';
        }
        break;
      case 'o':
        if (args[i].o == nullptr) {
          text << "null";
        } else {
          text << wl_resource_get_class(
              reinterpret_cast<wl_resource*>(args[i].o));
        }
        break;
      case 'n': {
        const wl_interface* interface = message->types[i];
        FML_CHECK(interface != nullptr);
        created.push_back(CreateObject(client, interface, version, args[i].n));
        text << interface->name;
        break;
      }
      case 'a':
        text << "array";
        break;
      case 'h':
        close(args[i].h);
        text << "fd";
        break;
    }
    i++;
  }
  text << ")";
  requests_[wl_resource_get_class(resource)].push_back(text.str());

  std::string request =
      std::string(wl_resource_get_class(resource)) + "." + message->name;
  if (request == "xdg_wm_base.get_xdg_surface") {
    xdg_surface_surfaces_[created[0]] =
        reinterpret_cast<wl_resource*>(args[1].o);
  } else if (request == "xdg_surface.get_toplevel") {
    toplevel_xdg_surfaces_[created[0]] = resource;
  } else if (request == "wl_surface.commit" &&
             configured_surfaces_.count(resource) == 0) {
    for (const auto& [toplevel, xdg_surface] : toplevel_xdg_surfaces_) {
      auto it = xdg_surface_surfaces_.find(xdg_surface);
      if (it != xdg_surface_surfaces_.end() && it->second == resource) {
        configured_surfaces_.insert(resource);
        ConfigureToplevelOnThread(toplevel, 0, 0);
        break;
      }
    }
  }

  if (IsDestructor(message)) {
    wl_resource_destroy(resource);
  }
}

void FakeWaylandCompositor::SendEventOnThread(wl_resource* object,
                                              const std::string& event,
                                              wl_argument* args) {
  auto it = std::find_if(objects_.begin(), objects_.end(),
                         [object](const auto& o) { return o.first == object; });
  FML_CHECK(it != objects_.end()) << "Object has been destroyed";
  const wl_interface* interface = it->second;
  for (int i = 0; i < interface->event_count; i++) {
    if (event == interface->events[i].name) {
      wl_resource_post_event_array(object, i, args);
      return;
    }
  }
  FML_LOG(FATAL) << interface->name << " has no event " << event;
}

uint32_t FakeWaylandCompositor::ConfigureToplevelOnThread(wl_resource* toplevel,
                                                          int32_t width,
                                                          int32_t height) {
  wl_array states;
  wl_array_init(&states);
  wl_argument toplevel_args[3];
  toplevel_args[0].i = width;
  toplevel_args[1].i = height;
  toplevel_args[2].a = &states;
  SendEventOnThread(toplevel, "configure", toplevel_args);
  wl_array_release(&states);

  uint32_t serial = wl_display_next_serial(display_);
  wl_argument surface_args[1];
  surface_args[0].u = serial;
  SendEventOnThread(toplevel_xdg_surfaces_[toplevel], "configure",
                    surface_args);
  return serial;
}

void FakeWaylandCompositor::BindGlobal(wl_client* client,
                                       void* data,
                                       uint32_t version,
                                       uint32_t id) {
  auto* global = static_cast<Global*>(data);
  global->compositor->CreateObject(client, global->interface, version, id);
}

int FakeWaylandCompositor::DispatchRequest(const void* implementation,
                                           void* target,
                                           uint32_t opcode,
                                           const wl_message* message,
                                           wl_argument* args) {
  auto* self =
      static_cast<FakeWaylandCompositor*>(const_cast<void*>(implementation));
  self->HandleRequest(static_cast<wl_resource*>(target), message, args);
  return 0;
}

void FakeWaylandCompositor::DestroyObject(wl_resource* resource) {
  auto* self =
      static_cast<FakeWaylandCompositor*>(wl_resource_get_user_data(resource));
  self->objects_.erase(
      std::remove_if(self->objects_.begin(), self->objects_.end(),
                     [resource](const auto& o) { return o.first == resource; }),
      self->objects_.end());
  self->xdg_surface_surfaces_.erase(resource);
  self->toplevel_xdg_surfaces_.erase(resource);
  self->configured_surfaces_.erase(resource);
}

int FakeWaylandCompositor::HandleWake(int fd, uint32_t mask, void* data) {
  auto* self = static_cast<FakeWaylandCompositor*>(data);
  uint64_t value;
  if (read(fd, &value, sizeof(value)) < 0) {
    return 0;
  }
  std::lock_guard<std::mutex> lock(self->task_mutex_);
  if (self->task_ != nullptr) {
    (*self->task_)();
    self->task_ = nullptr;
    self->task_condition_.notify_all();
  }
  return 0;
}

wl_argument IntArgument(int32_t value) {
  wl_argument argument;
  argument.i = value;
  return argument;
}

wl_argument UintArgument(uint32_t value) {
  wl_argument argument;
  argument.u = value;
  return argument;
}

wl_argument FixedArgument(double value) {
  wl_argument argument;
  argument.f = wl_fixed_from_double(value);
  return argument;
}

wl_argument ObjectArgument(wl_resource* value) {
  wl_argument argument;
  argument.o = reinterpret_cast<wl_object*>(value);
  return argument;
}

wl_argument ArrayArgument(wl_array* value) {
  wl_argument argument;
  argument.a = value;
  return argument;
}

wl_argument FdArgument(int32_t fd) {
  wl_argument argument;
  argument.h = fd;
  return argument;
}

}  // namespace flutter::testing
