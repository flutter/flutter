// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_FLUTTER_LINUX_ENGINE_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_FLUTTER_LINUX_ENGINE_H_

#include <filesystem>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/linux_next/compositor.h"
#include "flutter/shell/platform/linux_next/egl_manager.h"
#include "flutter/shell/platform/linux_next/flutter_linux_application.h"
#include "flutter/shell/platform/linux_next/keyboard_manager.h"
#include "flutter/shell/platform/linux_next/mouse_cursor_plugin.h"
#include "flutter/shell/platform/linux_next/platform_messenger.h"
#include "flutter/shell/platform/linux_next/public/flutter_linux_result.h"

namespace flutter {

class FlutterLinuxView;

// The ID of the view the framework expects to exist from when it starts.
// The engine always has a view with this ID, which apps that use runApp
// render into. It's used by the first view created, and is added to and
// removed from the engine differently to other views.
constexpr FlutterViewId kImplicitViewId = 0;

// An instance of the Flutter engine, running on the platform thread of an
// application.
class FlutterLinuxEngine : public PlatformMessenger {
 public:
  struct Properties {
    std::filesystem::path assets_path;
    std::filesystem::path icu_data_path;
    std::filesystem::path aot_library_path;
    std::string dart_entrypoint;
    std::vector<std::string> dart_entrypoint_arguments;
  };

  // Creates an engine in |application|, which must outlive the engine.
  // Returns nullptr on failure. Sets |result| to the result.
  static std::unique_ptr<FlutterLinuxEngine> Create(
      FlutterLinuxApplication* application,
      Properties properties,
      FlutterLinuxResult* result);

  ~FlutterLinuxEngine() override;

  // Starts running Dart code.
  //
  // Must only be called once; calling it more than once is a programming
  // error.
  FlutterLinuxResult Run();

  // Returns true if the engine is running.
  bool running() const { return engine_ != nullptr; }

  FlutterLinuxApplication* application() const { return application_; }

  // The embedder API functions the engine calls, which tests can replace.
  FlutterEngineProcTable& embedder_api() { return embedder_api_; }

  // Creates a view in a window of |width| x |height| logical pixels. Views
  // can be created before or after the engine runs. Returns nullptr on
  // failure. Sets |result| to the result.
  //
  // The view must be removed with RemoveView before it is destroyed.
  std::unique_ptr<FlutterLinuxView> CreateView(int width,
                                               int height,
                                               FlutterLinuxResult* result);

  // Stops showing the engine's output in |view| and removes it from the
  // engine.
  void RemoveView(FlutterLinuxView* view);

  // Tells the engine the size and scale of a view.
  void SendWindowMetrics(const FlutterWindowMetricsEvent& event);

  // Sends pointer events to the engine.
  void SendPointerEvents(const FlutterPointerEvent* events, size_t count);

  // Sends a key event to the engine.
  void SendKeyEvent(const FlutterKeyEvent& event);

  // Handles keyboard input for the engine's views.
  KeyboardManager* keyboard_manager() const { return keyboard_manager_.get(); }

  // Called when the user requests |view| be closed.
  void OnViewCloseRequested(FlutterLinuxView* view);

  // The cursor to show over the engine's views, a wp_cursor_shape_device_v1
  // shape or kHiddenCursorShape.
  uint32_t cursor() const { return mouse_cursor_plugin_->cursor(); }

  // |PlatformMessenger|
  void SendMessage(const std::string& channel,
                   const std::vector<uint8_t>& message) override;

  // |PlatformMessenger|
  void SetMessageHandler(const std::string& channel,
                         MessageHandler handler) override;

 private:
  FlutterLinuxEngine(FlutterLinuxApplication* application,
                     Properties properties);

  bool Initialize();

  // The configuration for how the engine renders.
  FlutterRendererConfig GetRendererConfig();

  // Tells the running engine about |view|.
  void AddViewToEngine(FlutterLinuxView* view);

  // Tells the running engine |view| has been removed.
  void RemoveViewFromEngine(FlutterLinuxView* view);

  // Schedules |task| to run on the platform thread.
  void PostFlutterTask(FlutterTask task, uint64_t target_time_nanos);

  // Handles a message sent from the framework.
  void HandlePlatformMessage(const FlutterPlatformMessage* message);

  // Shows the cursor the framework requested.
  void OnCursorChanged(uint32_t shape);

  FlutterLinuxApplication* application_;
  Properties properties_;
  FlutterEngineProcTable embedder_api_ = {};
  FlutterEngineAOTData aot_data_ = nullptr;
  FLUTTER_API_SYMBOL(FlutterEngine) engine_ = nullptr;

  // The contexts the engine renders with, which must outlive |compositor_|.
  std::unique_ptr<EGLManager> egl_;
  std::unique_ptr<Compositor> compositor_;

  // The views of this engine, which are owned by their creators.
  std::map<FlutterViewId, FlutterLinuxView*> views_;
  FlutterViewId next_view_id_ = 0;

  // Handlers for messages from the framework, by channel. Declared before
  // the plugins so they can remove their handlers when destroyed.
  std::map<std::string, MessageHandler> message_handlers_;

  std::unique_ptr<MouseCursorPlugin> mouse_cursor_plugin_;
  std::unique_ptr<KeyboardManager> keyboard_manager_;

  // Tasks scheduled on the event loop hold a weak reference to this, so they
  // don't run after the engine is destroyed.
  std::shared_ptr<bool> alive_ = std::make_shared<bool>(true);

  FML_DISALLOW_COPY_AND_ASSIGN(FlutterLinuxEngine);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_FLUTTER_LINUX_ENGINE_H_
