// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/flutter_linux_engine.h"

#include <chrono>

#include "flutter/fml/logging.h"
#include "flutter/shell/platform/common/engine_switches.h"
#include "flutter/shell/platform/linux_next/flutter_linux_view.h"

namespace flutter {

namespace {

// Converts a Flutter task target time to an event loop time.
EventLoop::TimePoint ToEventLoopTime(uint64_t target_time_nanos,
                                     uint64_t engine_now_nanos) {
  auto delay = std::chrono::nanoseconds(0);
  if (target_time_nanos > engine_now_nanos) {
    delay = std::chrono::nanoseconds(target_time_nanos - engine_now_nanos);
  }
  return EventLoop::Clock::now() +
         std::chrono::duration_cast<EventLoop::Clock::duration>(delay);
}

}  // namespace

std::unique_ptr<FlutterLinuxEngine> FlutterLinuxEngine::Create(
    FlutterLinuxApplication* application,
    Properties properties,
    FlutterLinuxResult* result) {
  std::unique_ptr<FlutterLinuxEngine> engine(
      new FlutterLinuxEngine(application, std::move(properties)));
  if (!engine->Initialize()) {
    *result = kFlutterLinuxResultFailed;
    return nullptr;
  }
  *result = kFlutterLinuxResultSuccess;
  return engine;
}

FlutterLinuxEngine::FlutterLinuxEngine(FlutterLinuxApplication* application,
                                       Properties properties)
    : application_(application), properties_(std::move(properties)) {
  embedder_api_.struct_size = sizeof(FlutterEngineProcTable);
  FlutterEngineGetProcAddresses(&embedder_api_);

  mouse_cursor_plugin_ = std::make_unique<MouseCursorPlugin>(
      this, [this](uint32_t shape) { OnCursorChanged(shape); });
  keyboard_manager_ = std::make_unique<KeyboardManager>(
      this, [this](const FlutterKeyEvent& event) { SendKeyEvent(event); });
}

FlutterLinuxEngine::~FlutterLinuxEngine() {
  if (engine_ != nullptr) {
    embedder_api_.Shutdown(engine_);
    engine_ = nullptr;
  }
  // The engine has stopped rendering, so the buffers can be freed before the
  // contexts they were created in.
  compositor_.reset();
  egl_.reset();
  if (aot_data_ != nullptr) {
    embedder_api_.CollectAOTData(aot_data_);
  }
}

bool FlutterLinuxEngine::Initialize() {
  egl_ = EGLManager::Create(application_->gpu()->display());
  if (!egl_) {
    return false;
  }
  compositor_ = std::make_unique<Compositor>(application_->gpu(), egl_.get(),
                                             application_->display());
  return true;
}

FlutterLinuxResult FlutterLinuxEngine::Run() {
  if (running()) {
    FML_LOG(ERROR) << "Engine is already running";
    return kFlutterLinuxResultInvalidState;
  }

  if (embedder_api_.RunsAOTCompiledDartCode() && aot_data_ == nullptr) {
    std::string elf_path = properties_.aot_library_path.string();
    FlutterEngineAOTDataSource source = {};
    source.type = kFlutterEngineAOTDataSourceTypeElfPath;
    source.elf_path = elf_path.c_str();
    if (embedder_api_.CreateAOTData(&source, &aot_data_) != kSuccess) {
      FML_LOG(ERROR) << "Unable to load AOT data from " << elf_path;
      return kFlutterLinuxResultFailed;
    }
  }

  std::string assets_path = properties_.assets_path.string();
  std::string icu_data_path = properties_.icu_data_path.string();

  // The flutter tool passes engine switches (e.g. the VM service port) in the
  // environment. The first argument is treated as the executable name and
  // ignored.
  std::vector<std::string> switches = GetSwitchesFromEnvironment();
  std::vector<const char*> argv = {"flutter"};
  for (const std::string& s : switches) {
    argv.push_back(s.c_str());
  }
  std::vector<const char*> entrypoint_argv;
  for (const std::string& s : properties_.dart_entrypoint_arguments) {
    entrypoint_argv.push_back(s.c_str());
  }

  // The UI and platform task runners are merged, so Dart code runs on the
  // platform thread.
  FlutterTaskRunnerDescription platform_task_runner = {};
  platform_task_runner.struct_size = sizeof(FlutterTaskRunnerDescription);
  platform_task_runner.user_data = this;
  platform_task_runner.runs_task_on_current_thread_callback =
      [](void* user_data) -> bool {
    return static_cast<FlutterLinuxEngine*>(user_data)
        ->application_->event_loop()
        ->RunsTasksOnCurrentThread();
  };
  platform_task_runner.post_task_callback =
      [](FlutterTask task, uint64_t target_time_nanos, void* user_data) {
        static_cast<FlutterLinuxEngine*>(user_data)->PostFlutterTask(
            task, target_time_nanos);
      };
  FlutterCustomTaskRunners custom_task_runners = {};
  custom_task_runners.struct_size = sizeof(FlutterCustomTaskRunners);
  custom_task_runners.platform_task_runner = &platform_task_runner;
  custom_task_runners.ui_task_runner = &platform_task_runner;

  FlutterProjectArgs args = {};
  args.struct_size = sizeof(FlutterProjectArgs);
  args.shutdown_dart_vm_when_done = true;
  args.assets_path = assets_path.c_str();
  args.icu_data_path = icu_data_path.c_str();
  args.command_line_argc = static_cast<int>(argv.size());
  args.command_line_argv = argv.data();
  args.engine_id = reinterpret_cast<int64_t>(this);
  if (!properties_.dart_entrypoint.empty()) {
    args.custom_dart_entrypoint = properties_.dart_entrypoint.c_str();
  }
  args.dart_entrypoint_argc = static_cast<int>(entrypoint_argv.size());
  args.dart_entrypoint_argv =
      entrypoint_argv.empty() ? nullptr : entrypoint_argv.data();
  args.platform_message_callback = [](const FlutterPlatformMessage* message,
                                      void* user_data) {
    static_cast<FlutterLinuxEngine*>(user_data)->HandlePlatformMessage(message);
  };
  args.custom_task_runners = &custom_task_runners;
  args.aot_data = aot_data_;

  FlutterRendererConfig renderer_config = GetRendererConfig();

  FlutterCompositor compositor = {};
  compositor_->GetFlutterCompositor(&compositor);
  args.compositor = &compositor;

  FlutterEngineResult result = embedder_api_.Run(
      FLUTTER_ENGINE_VERSION, &renderer_config, &args, this, &engine_);
  if (result != kSuccess || engine_ == nullptr) {
    FML_LOG(ERROR) << "Failed to start Flutter engine: error " << result;
    engine_ = nullptr;
    return kFlutterLinuxResultFailed;
  }

  for (const auto& [view_id, view] : views_) {
    AddViewToEngine(view);
  }

  return kFlutterLinuxResultSuccess;
}

std::unique_ptr<FlutterLinuxView> FlutterLinuxEngine::CreateView(
    int width,
    int height,
    FlutterLinuxResult* result) {
  FlutterViewId view_id = next_view_id_++;
  Window::Params params;
  params.width = width;
  params.height = height;
  params.application_id = application_->application_id();
  std::unique_ptr<FlutterLinuxView> view =
      FlutterLinuxView::Create(this, view_id, params);
  if (!view) {
    FML_LOG(ERROR) << "Failed to create window for view " << view_id;
    *result = kFlutterLinuxResultFailed;
    return nullptr;
  }
  *result = kFlutterLinuxResultSuccess;

  views_[view_id] = view.get();
  compositor_->AddView(view_id, view.get());
  if (running()) {
    AddViewToEngine(view.get());
  }
  return view;
}

void FlutterLinuxEngine::AddViewToEngine(FlutterLinuxView* view) {
  FlutterWindowMetricsEvent metrics = view->GetWindowMetrics();
  // The implicit view always exists in the engine, so it's "added" by giving
  // it a size.
  if (view->view_id() == kImplicitViewId) {
    SendWindowMetrics(metrics);
    return;
  }

  FlutterAddViewInfo info = {};
  info.struct_size = sizeof(FlutterAddViewInfo);
  info.view_id = view->view_id();
  info.view_metrics = &metrics;
  info.add_view_callback = [](const FlutterAddViewResult* result) {
    if (!result->added) {
      FML_LOG(ERROR) << "Failed to add view to engine";
    }
  };
  if (embedder_api_.AddView(engine_, &info) != kSuccess) {
    FML_LOG(ERROR) << "Failed to add view " << view->view_id();
  }
}

void FlutterLinuxEngine::RemoveView(FlutterLinuxView* view) {
  // Once removed from the compositor no frames are shown in the view, so
  // there is no need to wait for the engine to finish with it.
  compositor_->RemoveView(view->view_id());
  if (running()) {
    RemoveViewFromEngine(view);
  }
  views_.erase(view->view_id());
}

void FlutterLinuxEngine::RemoveViewFromEngine(FlutterLinuxView* view) {
  // The implicit view can't be removed from the engine, so it's "removed" by
  // making it empty. The engine doesn't render empty views, so this stops
  // frames for it being rendered into buffers that are never shown.
  if (view->view_id() == kImplicitViewId) {
    FlutterWindowMetricsEvent metrics = view->GetWindowMetrics();
    metrics.width = 0;
    metrics.height = 0;
    SendWindowMetrics(metrics);
    return;
  }

  FlutterRemoveViewInfo info = {};
  info.struct_size = sizeof(FlutterRemoveViewInfo);
  info.view_id = view->view_id();
  info.remove_view_callback = [](const FlutterRemoveViewResult* result) {};
  if (embedder_api_.RemoveView(engine_, &info) != kSuccess) {
    FML_LOG(ERROR) << "Failed to remove view " << view->view_id();
  }
}

void FlutterLinuxEngine::SendWindowMetrics(
    const FlutterWindowMetricsEvent& event) {
  if (engine_ == nullptr) {
    return;
  }
  embedder_api_.SendWindowMetricsEvent(engine_, &event);
}

void FlutterLinuxEngine::SendPointerEvents(const FlutterPointerEvent* events,
                                           size_t count) {
  if (engine_ == nullptr || count == 0) {
    return;
  }
  embedder_api_.SendPointerEvent(engine_, events, count);
}

void FlutterLinuxEngine::OnViewCloseRequested(FlutterLinuxView* view) {
  // Views are created by the application's runner, so closing any of them
  // ends the application.
  application_->Quit();
}

void FlutterLinuxEngine::PostFlutterTask(FlutterTask task,
                                         uint64_t target_time_nanos) {
  EventLoop::TimePoint target_time =
      ToEventLoopTime(target_time_nanos, embedder_api_.GetCurrentTime());
  application_->event_loop()->PostTask(
      [this, alive = std::weak_ptr<bool>(alive_), task]() {
        if (!alive.expired() && engine_ != nullptr) {
          embedder_api_.RunTask(engine_, &task);
        }
      },
      target_time);
}

void FlutterLinuxEngine::SendKeyEvent(const FlutterKeyEvent& event) {
  if (engine_ == nullptr) {
    return;
  }
  embedder_api_.SendKeyEvent(engine_, &event, nullptr, nullptr);
}

void FlutterLinuxEngine::SendMessage(const std::string& channel,
                                     const std::vector<uint8_t>& message) {
  if (engine_ == nullptr) {
    return;
  }
  FlutterPlatformMessage platform_message = {};
  platform_message.struct_size = sizeof(FlutterPlatformMessage);
  platform_message.channel = channel.c_str();
  platform_message.message = message.data();
  platform_message.message_size = message.size();
  embedder_api_.SendPlatformMessage(engine_, &platform_message);
}

void FlutterLinuxEngine::SetMessageHandler(const std::string& channel,
                                           MessageHandler handler) {
  if (handler) {
    message_handlers_[channel] = std::move(handler);
  } else {
    message_handlers_.erase(channel);
  }
}

void FlutterLinuxEngine::HandlePlatformMessage(
    const FlutterPlatformMessage* message) {
  // Sends the response to the message exactly once. If the handler drops
  // the response without sending it, an empty response is sent so the
  // framework knows the message was not handled.
  class Responder {
   public:
    Responder(FlutterLinuxEngine* engine,
              const FlutterPlatformMessageResponseHandle* handle)
        : engine_(engine), alive_(engine->alive_), handle_(handle) {}
    ~Responder() { Respond({}); }

    void Respond(const std::vector<uint8_t>& response) {
      if (handle_ == nullptr) {
        return;
      }
      const FlutterPlatformMessageResponseHandle* handle = handle_;
      handle_ = nullptr;
      if (alive_.expired() || engine_->engine_ == nullptr) {
        return;
      }
      engine_->embedder_api_.SendPlatformMessageResponse(
          engine_->engine_, handle, response.data(), response.size());
    }

   private:
    FlutterLinuxEngine* engine_;
    std::weak_ptr<bool> alive_;
    const FlutterPlatformMessageResponseHandle* handle_;
  };
  auto responder = std::make_shared<Responder>(this, message->response_handle);

  auto it = message_handlers_.find(message->channel);
  if (it == message_handlers_.end()) {
    return;
  }
  // Copied so the handler can replace itself.
  MessageHandler handler = it->second;
  handler(message->message, message->message_size,
          [responder](const std::vector<uint8_t>& response) {
            responder->Respond(response);
          });
}

void FlutterLinuxEngine::OnCursorChanged(uint32_t shape) {
  // Only the window the pointer is over changes its cursor.
  for (const auto& [view_id, view] : views_) {
    view->window()->SetCursor(shape);
  }
}

FlutterRendererConfig FlutterLinuxEngine::GetRendererConfig() {
  FML_LOG(INFO) << "Rendering with OpenGL ES on "
                << (egl_->gl_renderer().empty() ? "unknown GPU"
                                                : egl_->gl_renderer());

  FlutterRendererConfig config = {};
  config.type = kOpenGL;
  config.open_gl.struct_size = sizeof(FlutterOpenGLRendererConfig);
  config.open_gl.make_current = [](void* user_data) -> bool {
    return static_cast<FlutterLinuxEngine*>(user_data)
        ->egl_->MakeRenderContextCurrent();
  };
  config.open_gl.clear_current = [](void* user_data) -> bool {
    return static_cast<FlutterLinuxEngine*>(user_data)->egl_->ClearCurrent();
  };
  // Frames are presented by the compositor, so these are never used.
  config.open_gl.present = [](void* user_data) -> bool { return true; };
  config.open_gl.fbo_callback = [](void* user_data) -> uint32_t { return 0; };
  config.open_gl.make_resource_current = [](void* user_data) -> bool {
    return static_cast<FlutterLinuxEngine*>(user_data)
        ->egl_->MakeResourceContextCurrent();
  };
  config.open_gl.gl_proc_resolver = [](void* user_data,
                                       const char* name) -> void* {
    return reinterpret_cast<void*>(eglGetProcAddress(name));
  };
  return config;
}

}  // namespace flutter
