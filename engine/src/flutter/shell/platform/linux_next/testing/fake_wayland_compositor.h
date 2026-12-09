// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_TESTING_FAKE_WAYLAND_COMPOSITOR_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_TESTING_FAKE_WAYLAND_COMPOSITOR_H_

#include <wayland-util.h>

#include <condition_variable>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include "flutter/fml/macros.h"
#include "flutter/fml/unique_fd.h"

struct wl_client;
struct wl_display;
struct wl_event_loop;
struct wl_event_source;
struct wl_global;
struct wl_resource;

namespace flutter::testing {

// A Wayland compositor for tests, which runs on its own thread.
//
// Requests are recorded rather than implemented, except that toplevels are
// configured when their surface is first committed. Tests send events to
// simulate the compositor's behavior.
//
// The methods must be called on the test thread. Requests made by the client
// are only seen by the compositor after it has done a roundtrip.
class FakeWaylandCompositor {
 public:
  // Starts a compositor with wl_compositor, wl_shm and xdg_wm_base globals.
  // The next call to wl_display_connect(nullptr) connects to it.
  FakeWaylandCompositor();
  ~FakeWaylandCompositor();

  // Advertises a global for |interface|.
  wl_global* AddGlobal(const wl_interface* interface, uint32_t version);

  // Removes a global added by AddGlobal.
  void RemoveGlobal(wl_global* global);

  // Returns the objects the client has created with |interface|, in the order
  // they were created.
  std::vector<wl_resource*> GetObjects(const std::string& interface);

  // Returns the most recently created object with |interface|, or nullptr if
  // there are none.
  wl_resource* GetObject(const std::string& interface);

  // Returns the requests made on objects with |interface|, formatted like
  // set_title("Hello").
  std::vector<std::string> GetRequests(const std::string& interface);

  // Sends the event called |event| to |object|.
  void SendEvent(wl_resource* object,
                 const std::string& event,
                 std::vector<wl_argument> args = {});

  // Configures |toplevel| with a new size. Returns the serial of the
  // configure.
  uint32_t ConfigureToplevel(wl_resource* toplevel,
                             int32_t width,
                             int32_t height);

  // Returns a new serial for an event.
  uint32_t NextSerial();

 private:
  struct Global;

  // Runs |task| on the compositor thread and waits for it to complete.
  void Run(const std::function<void()>& task);

  void RunThread();

  wl_resource* CreateObject(wl_client* client,
                            const wl_interface* interface,
                            uint32_t version,
                            uint32_t id);

  void HandleRequest(wl_resource* resource,
                     const wl_message* message,
                     wl_argument* args);

  void SendEventOnThread(wl_resource* object,
                         const std::string& event,
                         wl_argument* args);

  uint32_t ConfigureToplevelOnThread(wl_resource* toplevel,
                                     int32_t width,
                                     int32_t height);

  static void BindGlobal(wl_client* client,
                         void* data,
                         uint32_t version,
                         uint32_t id);
  static int DispatchRequest(const void* implementation,
                             void* target,
                             uint32_t opcode,
                             const wl_message* message,
                             wl_argument* args);
  static void DestroyObject(wl_resource* resource);
  static int HandleWake(int fd, uint32_t mask, void* data);

  wl_display* display_;
  wl_event_loop* event_loop_;
  wl_event_source* wake_source_;
  fml::UniqueFD wake_fd_;
  std::thread thread_;

  // The client end of the connection, until the client connects.
  int client_fd_;

  // Accessed on the compositor thread.
  bool quit_ = false;
  std::vector<std::unique_ptr<Global>> globals_;
  std::vector<std::pair<wl_resource*, const wl_interface*>> objects_;
  std::map<std::string, std::vector<std::string>> requests_;
  // The surfaces of xdg_surfaces, and the xdg_surfaces of xdg_toplevels.
  std::map<wl_resource*, wl_resource*> xdg_surface_surfaces_;
  std::map<wl_resource*, wl_resource*> toplevel_xdg_surfaces_;
  std::set<wl_resource*> configured_surfaces_;

  std::mutex task_mutex_;
  std::condition_variable task_condition_;
  const std::function<void()>* task_ = nullptr;

  FML_DISALLOW_COPY_AND_ASSIGN(FakeWaylandCompositor);
};

// Event arguments for FakeWaylandCompositor::SendEvent.
wl_argument IntArgument(int32_t value);
wl_argument UintArgument(uint32_t value);
wl_argument FixedArgument(double value);
wl_argument ObjectArgument(wl_resource* value);
// |value| must remain valid until the event is sent.
wl_argument ArrayArgument(wl_array* value);
// The file descriptor is duplicated, so |fd| remains owned by the caller.
wl_argument FdArgument(int32_t fd);

}  // namespace flutter::testing

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_TESTING_FAKE_WAYLAND_COMPOSITOR_H_
