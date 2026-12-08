// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/flutter_linux_engine.h"

#include <memory>
#include <string>
#include <vector>

#include "flutter/shell/platform/embedder/test_utils/proc_table_replacement.h"
#include "flutter/shell/platform/linux_next/flutter_linux_view.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

namespace {

// The handle the mock engine returns when run.
FLUTTER_API_SYMBOL(FlutterEngine)
const kEngineHandle =
    reinterpret_cast<FLUTTER_API_SYMBOL(FlutterEngine)>(0x1234);

}  // namespace

// Tests an engine with the embedder API replaced, so no Dart code is run.
// Requires a display server and GPU, as the engine renders with the
// application's GPU and views are shown in windows.
class FlutterLinuxEngineTest : public ::testing::Test {
 protected:
  void SetUp() override {
    FlutterLinuxResult result;
    application_ = FlutterLinuxApplication::Create(&result);
    if (application_ == nullptr) {
      GTEST_SKIP() << "No display server or GPU available";
    }
  }

  void TearDown() override {
    engine_.reset();
    application_.reset();
  }

  // Creates the engine with |properties|, replacing the embedder API
  // functions it calls so no real engine is used.
  void CreateEngine(FlutterLinuxEngine::Properties properties) {
    FlutterLinuxResult result;
    engine_ = FlutterLinuxEngine::Create(application_.get(),
                                         std::move(properties), &result);
    ASSERT_NE(engine_, nullptr);
    EXPECT_EQ(result, kFlutterLinuxResultSuccess);

    FlutterEngineProcTable& api = engine_->embedder_api();
    api.RunsAOTCompiledDartCode =
        MOCK_ENGINE_PROC(RunsAOTCompiledDartCode, []() { return false; });
    api.Run = MOCK_ENGINE_PROC(
        Run, [](size_t version, const FlutterRendererConfig* config,
                const FlutterProjectArgs* args, void* user_data,
                FLUTTER_API_SYMBOL(FlutterEngine)* engine_out) {
          *engine_out = kEngineHandle;
          return kSuccess;
        });
    api.Shutdown = MOCK_ENGINE_PROC(
        Shutdown,
        [](FLUTTER_API_SYMBOL(FlutterEngine) engine) { return kSuccess; });
    api.SendWindowMetricsEvent = MOCK_ENGINE_PROC(
        SendWindowMetricsEvent,
        [](FLUTTER_API_SYMBOL(FlutterEngine) engine,
           const FlutterWindowMetricsEvent* event) { return kSuccess; });
    api.AddView = MOCK_ENGINE_PROC(
        AddView, [](FLUTTER_API_SYMBOL(FlutterEngine) engine,
                    const FlutterAddViewInfo* info) { return kSuccess; });
    api.RemoveView = MOCK_ENGINE_PROC(
        RemoveView, [](FLUTTER_API_SYMBOL(FlutterEngine) engine,
                       const FlutterRemoveViewInfo* info) { return kSuccess; });
  }

  std::unique_ptr<FlutterLinuxView> CreateView() {
    FlutterLinuxResult result;
    std::unique_ptr<FlutterLinuxView> view =
        engine_->CreateView(100, 100, &result);
    EXPECT_NE(view, nullptr);
    EXPECT_EQ(result, kFlutterLinuxResultSuccess);
    return view;
  }

  // Removes |view| from the engine and destroys it.
  void DestroyView(std::unique_ptr<FlutterLinuxView> view) {
    engine_->RemoveView(view.get());
  }

  std::unique_ptr<FlutterLinuxApplication> application_;
  std::unique_ptr<FlutterLinuxEngine> engine_;
};

TEST_F(FlutterLinuxEngineTest, RunPassesProperties) {
  FlutterLinuxEngine::Properties properties;
  properties.assets_path = "/assets";
  properties.icu_data_path = "/icudtl.dat";
  properties.dart_entrypoint = "customMain";
  properties.dart_entrypoint_arguments = {"arg1", "arg2"};
  CreateEngine(std::move(properties));

  bool called = false;
  std::string assets_path;
  std::string icu_data_path;
  std::string dart_entrypoint;
  std::vector<std::string> dart_entrypoint_arguments;
  engine_->embedder_api().Run = MOCK_ENGINE_PROC(
      Run, ([&](size_t version, const FlutterRendererConfig* config,
                const FlutterProjectArgs* args, void* user_data,
                FLUTTER_API_SYMBOL(FlutterEngine)* engine_out) {
        called = true;
        assets_path = args->assets_path;
        icu_data_path = args->icu_data_path;
        dart_entrypoint = args->custom_dart_entrypoint;
        for (int i = 0; i < args->dart_entrypoint_argc; i++) {
          dart_entrypoint_arguments.push_back(args->dart_entrypoint_argv[i]);
        }
        *engine_out = kEngineHandle;
        return kSuccess;
      }));

  EXPECT_FALSE(engine_->running());
  EXPECT_EQ(engine_->Run(), kFlutterLinuxResultSuccess);
  EXPECT_TRUE(engine_->running());
  EXPECT_TRUE(called);
  EXPECT_EQ(assets_path, "/assets");
  EXPECT_EQ(icu_data_path, "/icudtl.dat");
  EXPECT_EQ(dart_entrypoint, "customMain");
  EXPECT_EQ(dart_entrypoint_arguments,
            (std::vector<std::string>{"arg1", "arg2"}));
}

TEST_F(FlutterLinuxEngineTest, RunFails) {
  CreateEngine({});
  engine_->embedder_api().Run = MOCK_ENGINE_PROC(
      Run, [](size_t version, const FlutterRendererConfig* config,
              const FlutterProjectArgs* args, void* user_data,
              FLUTTER_API_SYMBOL(FlutterEngine)* engine_out) {
        return kInvalidArguments;
      });

  EXPECT_EQ(engine_->Run(), kFlutterLinuxResultFailed);
  EXPECT_FALSE(engine_->running());
}

TEST_F(FlutterLinuxEngineTest, RunFailsWithoutAssets) {
  // The real embedder API is used, so the engine fails to load the assets.
  FlutterLinuxEngine::Properties properties;
  properties.assets_path = "/flutter-linux-test/no-such-assets";
  properties.icu_data_path = "/flutter-linux-test/no-such-icudtl.dat";
  properties.aot_library_path = "/flutter-linux-test/no-such-libapp.so";
  FlutterLinuxResult result;
  engine_ = FlutterLinuxEngine::Create(application_.get(),
                                       std::move(properties), &result);
  ASSERT_NE(engine_, nullptr);

  EXPECT_EQ(engine_->Run(), kFlutterLinuxResultFailed);
  EXPECT_FALSE(engine_->running());
}

TEST_F(FlutterLinuxEngineTest, RunTwiceFails) {
  CreateEngine({});
  EXPECT_EQ(engine_->Run(), kFlutterLinuxResultSuccess);
  EXPECT_EQ(engine_->Run(), kFlutterLinuxResultInvalidState);
  EXPECT_TRUE(engine_->running());
}

TEST_F(FlutterLinuxEngineTest, ShutdownWhenDestroyed) {
  CreateEngine({});
  int shutdown_count = 0;
  engine_->embedder_api().Shutdown = MOCK_ENGINE_PROC(
      Shutdown, ([&](FLUTTER_API_SYMBOL(FlutterEngine) engine) {
        EXPECT_EQ(engine, kEngineHandle);
        shutdown_count++;
        return kSuccess;
      }));

  EXPECT_EQ(engine_->Run(), kFlutterLinuxResultSuccess);
  engine_.reset();
  EXPECT_EQ(shutdown_count, 1);
}

TEST_F(FlutterLinuxEngineTest, NoShutdownIfNotRun) {
  CreateEngine({});
  bool shutdown_called = false;
  engine_->embedder_api().Shutdown = MOCK_ENGINE_PROC(
      Shutdown, ([&](FLUTTER_API_SYMBOL(FlutterEngine) engine) {
        shutdown_called = true;
        return kSuccess;
      }));

  engine_.reset();
  EXPECT_FALSE(shutdown_called);
}

TEST_F(FlutterLinuxEngineTest, CreateViewAssignsIds) {
  CreateEngine({});

  // IDs are assigned in order, starting with the implicit view.
  std::unique_ptr<FlutterLinuxView> view0 = CreateView();
  ASSERT_NE(view0, nullptr);
  EXPECT_EQ(view0->view_id(), kImplicitViewId);
  std::unique_ptr<FlutterLinuxView> view1 = CreateView();
  ASSERT_NE(view1, nullptr);
  EXPECT_EQ(view1->view_id(), 1);

  // IDs aren't reused.
  DestroyView(std::move(view0));
  std::unique_ptr<FlutterLinuxView> view2 = CreateView();
  ASSERT_NE(view2, nullptr);
  EXPECT_EQ(view2->view_id(), 2);

  DestroyView(std::move(view1));
  DestroyView(std::move(view2));
}

TEST_F(FlutterLinuxEngineTest, AddViewsWhenRun) {
  CreateEngine({});
  std::vector<FlutterWindowMetricsEvent> metrics_events;
  engine_->embedder_api().SendWindowMetricsEvent = MOCK_ENGINE_PROC(
      SendWindowMetricsEvent, ([&](FLUTTER_API_SYMBOL(FlutterEngine) engine,
                                   const FlutterWindowMetricsEvent* event) {
        metrics_events.push_back(*event);
        return kSuccess;
      }));
  std::vector<FlutterViewId> added_view_ids;
  engine_->embedder_api().AddView =
      MOCK_ENGINE_PROC(AddView, ([&](FLUTTER_API_SYMBOL(FlutterEngine) engine,
                                     const FlutterAddViewInfo* info) {
                         EXPECT_EQ(info->view_metrics->view_id, info->view_id);
                         EXPECT_GT(info->view_metrics->width, 0u);
                         EXPECT_GT(info->view_metrics->height, 0u);
                         added_view_ids.push_back(info->view_id);
                         return kSuccess;
                       }));

  // Views aren't added until the engine runs.
  std::unique_ptr<FlutterLinuxView> view0 = CreateView();
  std::unique_ptr<FlutterLinuxView> view1 = CreateView();
  EXPECT_TRUE(metrics_events.empty());
  EXPECT_TRUE(added_view_ids.empty());

  // The implicit view already exists in the engine, so it's given a size.
  EXPECT_EQ(engine_->Run(), kFlutterLinuxResultSuccess);
  ASSERT_EQ(metrics_events.size(), 1u);
  EXPECT_EQ(metrics_events[0].view_id, kImplicitViewId);
  EXPECT_GT(metrics_events[0].width, 0u);
  EXPECT_GT(metrics_events[0].height, 0u);
  EXPECT_EQ(added_view_ids, std::vector<FlutterViewId>{1});

  // Views created while running are added immediately.
  std::unique_ptr<FlutterLinuxView> view2 = CreateView();
  EXPECT_EQ(added_view_ids, (std::vector<FlutterViewId>{1, 2}));

  DestroyView(std::move(view0));
  DestroyView(std::move(view1));
  DestroyView(std::move(view2));
}

TEST_F(FlutterLinuxEngineTest, RemoveViews) {
  CreateEngine({});
  std::unique_ptr<FlutterLinuxView> view0 = CreateView();
  std::unique_ptr<FlutterLinuxView> view1 = CreateView();
  EXPECT_EQ(engine_->Run(), kFlutterLinuxResultSuccess);

  std::vector<FlutterWindowMetricsEvent> metrics_events;
  engine_->embedder_api().SendWindowMetricsEvent = MOCK_ENGINE_PROC(
      SendWindowMetricsEvent, ([&](FLUTTER_API_SYMBOL(FlutterEngine) engine,
                                   const FlutterWindowMetricsEvent* event) {
        metrics_events.push_back(*event);
        return kSuccess;
      }));
  std::vector<FlutterViewId> removed_view_ids;
  engine_->embedder_api().RemoveView = MOCK_ENGINE_PROC(
      RemoveView, ([&](FLUTTER_API_SYMBOL(FlutterEngine) engine,
                       const FlutterRemoveViewInfo* info) {
        removed_view_ids.push_back(info->view_id);
        return kSuccess;
      }));

  DestroyView(std::move(view1));
  EXPECT_EQ(removed_view_ids, std::vector<FlutterViewId>{1});
  EXPECT_TRUE(metrics_events.empty());

  // The implicit view can't be removed from the engine, so it's made empty.
  DestroyView(std::move(view0));
  EXPECT_EQ(removed_view_ids, std::vector<FlutterViewId>{1});
  ASSERT_EQ(metrics_events.size(), 1u);
  EXPECT_EQ(metrics_events[0].view_id, kImplicitViewId);
  EXPECT_EQ(metrics_events[0].width, 0u);
  EXPECT_EQ(metrics_events[0].height, 0u);
}

TEST_F(FlutterLinuxEngineTest, RunsPostedTasks) {
  CreateEngine({});
  FlutterTaskRunnerPostTaskCallback post_task = nullptr;
  void* post_task_user_data = nullptr;
  engine_->embedder_api().Run = MOCK_ENGINE_PROC(
      Run, ([&](size_t version, const FlutterRendererConfig* config,
                const FlutterProjectArgs* args, void* user_data,
                FLUTTER_API_SYMBOL(FlutterEngine)* engine_out) {
        const FlutterTaskRunnerDescription* runner =
            args->custom_task_runners->platform_task_runner;
        post_task = runner->post_task_callback;
        post_task_user_data = runner->user_data;
        *engine_out = kEngineHandle;
        return kSuccess;
      }));
  std::vector<uint64_t> run_tasks;
  engine_->embedder_api().RunTask = MOCK_ENGINE_PROC(
      RunTask,
      ([&](FLUTTER_API_SYMBOL(FlutterEngine) engine, const FlutterTask* task) {
        run_tasks.push_back(task->task);
        return kSuccess;
      }));

  EXPECT_EQ(engine_->Run(), kFlutterLinuxResultSuccess);
  ASSERT_NE(post_task, nullptr);

  FlutterTask task = {.runner = nullptr, .task = 42};
  post_task(task, 0, post_task_user_data);
  EXPECT_TRUE(run_tasks.empty());
  application_->event_loop()->Iterate(false);
  EXPECT_EQ(run_tasks, std::vector<uint64_t>{42});
}

TEST_F(FlutterLinuxEngineTest, PostedTasksNotRunAfterDestroyed) {
  CreateEngine({});
  FlutterTaskRunnerPostTaskCallback post_task = nullptr;
  void* post_task_user_data = nullptr;
  engine_->embedder_api().Run = MOCK_ENGINE_PROC(
      Run, ([&](size_t version, const FlutterRendererConfig* config,
                const FlutterProjectArgs* args, void* user_data,
                FLUTTER_API_SYMBOL(FlutterEngine)* engine_out) {
        const FlutterTaskRunnerDescription* runner =
            args->custom_task_runners->platform_task_runner;
        post_task = runner->post_task_callback;
        post_task_user_data = runner->user_data;
        *engine_out = kEngineHandle;
        return kSuccess;
      }));
  bool task_run = false;
  engine_->embedder_api().RunTask = MOCK_ENGINE_PROC(
      RunTask,
      ([&](FLUTTER_API_SYMBOL(FlutterEngine) engine, const FlutterTask* task) {
        task_run = true;
        return kSuccess;
      }));

  EXPECT_EQ(engine_->Run(), kFlutterLinuxResultSuccess);
  ASSERT_NE(post_task, nullptr);

  FlutterTask task = {.runner = nullptr, .task = 42};
  post_task(task, 0, post_task_user_data);
  engine_.reset();
  application_->event_loop()->Iterate(false);
  EXPECT_FALSE(task_run);
}

TEST_F(FlutterLinuxEngineTest, RespondsToPlatformMessages) {
  CreateEngine({});
  FlutterPlatformMessageCallback message_callback = nullptr;
  void* message_user_data = nullptr;
  engine_->embedder_api().Run = MOCK_ENGINE_PROC(
      Run, ([&](size_t version, const FlutterRendererConfig* config,
                const FlutterProjectArgs* args, void* user_data,
                FLUTTER_API_SYMBOL(FlutterEngine)* engine_out) {
        message_callback = args->platform_message_callback;
        message_user_data = user_data;
        *engine_out = kEngineHandle;
        return kSuccess;
      }));
  std::vector<const FlutterPlatformMessageResponseHandle*> responses;
  engine_->embedder_api().SendPlatformMessageResponse =
      MOCK_ENGINE_PROC(SendPlatformMessageResponse,
                       ([&](FLUTTER_API_SYMBOL(FlutterEngine) engine,
                            const FlutterPlatformMessageResponseHandle* handle,
                            const uint8_t* data, size_t data_length) {
                         // Messages aren't handled, which is indicated by an
                         // empty response.
                         EXPECT_EQ(data, nullptr);
                         EXPECT_EQ(data_length, 0u);
                         responses.push_back(handle);
                         return kSuccess;
                       }));

  EXPECT_EQ(engine_->Run(), kFlutterLinuxResultSuccess);
  ASSERT_NE(message_callback, nullptr);

  // Messages without a response handle don't expect a response.
  FlutterPlatformMessage message = {};
  message.struct_size = sizeof(FlutterPlatformMessage);
  message.channel = "test";
  message_callback(&message, message_user_data);
  EXPECT_TRUE(responses.empty());

  auto* handle =
      reinterpret_cast<const FlutterPlatformMessageResponseHandle*>(0x5678);
  message.response_handle = handle;
  message_callback(&message, message_user_data);
  EXPECT_EQ(responses,
            std::vector<const FlutterPlatformMessageResponseHandle*>{handle});
}

TEST_F(FlutterLinuxEngineTest, SendsPlatformMessagesToHandlers) {
  CreateEngine({});
  FlutterPlatformMessageCallback message_callback = nullptr;
  void* message_user_data = nullptr;
  engine_->embedder_api().Run = MOCK_ENGINE_PROC(
      Run, ([&](size_t version, const FlutterRendererConfig* config,
                const FlutterProjectArgs* args, void* user_data,
                FLUTTER_API_SYMBOL(FlutterEngine)* engine_out) {
        message_callback = args->platform_message_callback;
        message_user_data = user_data;
        *engine_out = kEngineHandle;
        return kSuccess;
      }));
  std::vector<std::vector<uint8_t>> responses;
  engine_->embedder_api().SendPlatformMessageResponse =
      MOCK_ENGINE_PROC(SendPlatformMessageResponse,
                       ([&](FLUTTER_API_SYMBOL(FlutterEngine) engine,
                            const FlutterPlatformMessageResponseHandle* handle,
                            const uint8_t* data, size_t data_length) {
                         responses.emplace_back(data, data + data_length);
                         return kSuccess;
                       }));
  std::vector<uint8_t> received;
  engine_->SetMessageHandler("respond",
                             [&](const uint8_t* data, size_t size,
                                 PlatformMessenger::ResponseCallback respond) {
                               received.assign(data, data + size);
                               respond({4, 5});
                             });
  engine_->SetMessageHandler(
      "ignore", [](const uint8_t* data, size_t size,
                   PlatformMessenger::ResponseCallback respond) {});

  EXPECT_EQ(engine_->Run(), kFlutterLinuxResultSuccess);
  ASSERT_NE(message_callback, nullptr);

  const uint8_t data[] = {1, 2, 3};
  FlutterPlatformMessage message = {};
  message.struct_size = sizeof(FlutterPlatformMessage);
  message.channel = "respond";
  message.message = data;
  message.message_size = sizeof(data);
  message.response_handle =
      reinterpret_cast<const FlutterPlatformMessageResponseHandle*>(0x5678);
  message_callback(&message, message_user_data);
  EXPECT_EQ(received, (std::vector<uint8_t>{1, 2, 3}));

  // A handler that doesn't respond sends an empty response.
  message.channel = "ignore";
  message_callback(&message, message_user_data);

  // Removed handlers no longer receive messages.
  engine_->SetMessageHandler("respond", nullptr);
  received.clear();
  message.channel = "respond";
  message_callback(&message, message_user_data);
  EXPECT_TRUE(received.empty());

  EXPECT_EQ(responses, (std::vector<std::vector<uint8_t>>{{4, 5}, {}, {}}));
}

TEST_F(FlutterLinuxEngineTest, CloseRequestQuitsApplication) {
  CreateEngine({});
  std::unique_ptr<FlutterLinuxView> view = CreateView();

  // Run returns immediately if the application has been asked to quit.
  engine_->OnViewCloseRequested(view.get());
  application_->Run();

  DestroyView(std::move(view));
}

}  // namespace testing
}  // namespace flutter
