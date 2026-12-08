// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#define FML_USED_ON_EMBEDDER

#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterShell.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterShell_Internal.h"

#include <pthread.h>
#include <memory>
#include <string>

#include "flutter/fml/logging.h"
#include "flutter/fml/memory/weak_ptr.h"
#include "flutter/fml/message_loop.h"
#include "flutter/fml/thread.h"
#include "flutter/shell/common/rasterizer.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterFMLTaskRunner+FML.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterFMLTaskRunner.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPlatformViewsController.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/profiler_metrics_ios.h"
#include "flutter/shell/profiling/sampling_profiler.h"

FLUTTER_ASSERT_ARC

namespace {

constexpr int kNumProfilerSamplesPerSec = 5;

/// Inheriting ThreadConfigurer and use iOS platform thread API to configure the thread priorities
/// Using iOS platform thread API to configure thread priority
void IOSPlatformThreadConfigSetter(const fml::Thread::ThreadConfig& config) {
  // set thread name
  fml::Thread::SetCurrentThreadName(config);

  // set thread priority
  switch (config.priority) {
    case fml::Thread::ThreadPriority::kBackground: {
      pthread_set_qos_class_self_np(QOS_CLASS_BACKGROUND, 0);
      [[NSThread currentThread] setThreadPriority:0];
      break;
    }
    case fml::Thread::ThreadPriority::kNormal: {
      pthread_set_qos_class_self_np(QOS_CLASS_DEFAULT, 0);
      [[NSThread currentThread] setThreadPriority:0.5];
      break;
    }
    case fml::Thread::ThreadPriority::kRaster:
    case fml::Thread::ThreadPriority::kDisplay: {
      pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
      [[NSThread currentThread] setThreadPriority:1.0];
      sched_param param{};
      int policy;
      pthread_t thread = pthread_self();
      if (!pthread_getschedparam(thread, &policy, &param)) {
        param.sched_priority = 50;
        pthread_setschedparam(thread, policy, &param);
      }
      break;
    }
  }
}

bool IsProfilerEnabled() {
  bool profilerEnabled = false;
#if (FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_DEBUG) || \
    (FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_PROFILE)
  profilerEnabled = true;
#endif
  return profilerEnabled;
}

NSString* GenerateThreadLabel(NSString* labelPrefix) {
  static size_t s_shellCount = 0;
  return [NSString stringWithFormat:@"%@.%zu", labelPrefix, ++s_shellCount];
}

flutter::ThreadHost MakeThreadHost(NSString* thread_label) {
  // The current thread will be used as the platform thread. Ensure that the message loop is
  // initialized.
  fml::MessageLoop::EnsureInitializedForCurrentThread();

  // No dedicated UI thread is created: on iOS the UI thread is always merged onto the platform
  // thread. FlutterDartProject rejects any other threading configuration at startup.
  uint32_t threadHostType = flutter::ThreadHost::Type::kRaster | flutter::ThreadHost::Type::kIo;

  if (IsProfilerEnabled()) {
    threadHostType = threadHostType | flutter::ThreadHost::Type::kProfiler;
  }

  flutter::ThreadHost::ThreadHostConfig host_config(thread_label.UTF8String, threadHostType,
                                                    IOSPlatformThreadConfigSetter);

  host_config.raster_config =
      fml::Thread::ThreadConfig(flutter::ThreadHost::ThreadHostConfig::MakeThreadName(
                                    flutter::ThreadHost::Type::kRaster, thread_label.UTF8String),
                                fml::Thread::ThreadPriority::kRaster);

  host_config.io_config =
      fml::Thread::ThreadConfig(flutter::ThreadHost::ThreadHostConfig::MakeThreadName(
                                    flutter::ThreadHost::Type::kIo, thread_label.UTF8String),
                                fml::Thread::ThreadPriority::kNormal);

  return (flutter::ThreadHost){host_config};
}

void SetEntryPoint(flutter::Settings* settings, NSString* entrypoint, NSString* libraryURI) {
  if (libraryURI) {
    FML_DCHECK(entrypoint) << "Must specify entrypoint if specifying library";
    settings->advisory_script_entrypoint = entrypoint.UTF8String;
    settings->advisory_script_uri = libraryURI.UTF8String;
  } else if (entrypoint) {
    settings->advisory_script_entrypoint = entrypoint.UTF8String;
    settings->advisory_script_uri = std::string("main.dart");
  } else {
    settings->advisory_script_entrypoint = std::string("main");
    settings->advisory_script_uri = std::string("main.dart");
  }
}

}  // namespace

@implementation FlutterShell {
  // Explicit ivars are destroyed in reverse declaration order, matching -destroyShell. ~Shell
  // posts tasks to the raster and IO threads and waits for them, so _shell is declared after
  // _threadHost. Raster thread callbacks can read the task runner wrappers until the shell is
  // gone, so they are declared first.
  FlutterFMLTaskRunner* _platformTaskRunner;
  FlutterFMLTaskRunner* _rasterTaskRunner;
  std::shared_ptr<flutter::ThreadHost> _threadHost;
  std::shared_ptr<flutter::SamplingProfiler> _profiler;
  std::unique_ptr<flutter::Shell> _shell;
}

- (instancetype)init {
  return [super init];
}

- (void)createThreadHostWithLabelPrefix:(NSString*)labelPrefix {
  FML_DCHECK(NSThread.isMainThread);
  _threadLabel = GenerateThreadLabel(labelPrefix);
  _threadHost = std::make_shared<flutter::ThreadHost>(MakeThreadHost(_threadLabel));
}

- (void)inheritSharedResourcesFromBackend:(FlutterShell*)backend {
  FML_DCHECK(backend);
  FML_DCHECK(!_threadHost);
  _threadLabel = backend->_threadLabel;
  _threadHost = backend->_threadHost;
  _profiler = backend->_profiler;
}

- (void)startProfilerIfEnabled {
  if (!IsProfilerEnabled()) {
    return;
  }
  FML_DCHECK(_threadHost && !_threadHost->name_prefix.empty());
  _profiler = std::make_shared<flutter::SamplingProfiler>(
      _threadHost->name_prefix.c_str(), _threadHost->profiler_thread->GetTaskRunner(),
      []() {
        flutter::ProfilerMetricsIOS profiler_metrics;
        return profiler_metrics.GenerateSample();
      },
      kNumProfilerSamplesPerSec);
  _profiler->Start();
}

- (void)destroyThreadHost {
  // The profiler's destructor posts to the profiler thread and waits, so it
  // must be destroyed before _threadHost.
  _profiler.reset();
  _threadHost.reset();
  _threadLabel = nil;
}

- (const flutter::ThreadHost*)threadHost {
  return _threadHost.get();
}

#pragma mark - Shell

- (BOOL)isShellRunning {
  return _shell != nullptr;
}

- (flutter::Shell&)shell {
  FML_DCHECK(_shell);
  return *_shell;
}

- (flutter::PlatformViewIOS*)platformView {
  if (!_shell) {
    return nullptr;
  }
  // Static-cast safe since this class always creates PlatformViewIOS instances.
  return static_cast<flutter::PlatformViewIOS*>(_shell->GetPlatformView().get());
}

- (std::unique_ptr<flutter::Shell>)createShellWithSettings:(flutter::Settings)settings
                                              platformData:
                                                  (const flutter::PlatformData&)platformData
                                                entrypoint:(NSString*)entrypoint
                                                libraryURI:(NSString*)libraryURI {
  FML_DCHECK(!_shell);
  id<FlutterEngineBackendDelegate> delegate = self.delegate;
  FML_DCHECK(delegate);

  SetEntryPoint(&settings, entrypoint, libraryURI);

  [self createThreadHostWithLabelPrefix:delegate.labelPrefix];

  // Shell::Create invokes this callback synchronously and does not retain it, so a strong capture
  // would be safe today. Capture weakly anyway so the backend's lifetime never depends on it.
  __weak FlutterShell* weakSelf = self;
  flutter::Shell::CreateCallback<flutter::PlatformView> on_create_platform_view =
      [weakSelf](flutter::Shell& shell) {
        id<FlutterEngineBackendDelegate> delegate = weakSelf.delegate;
        if (!delegate) {
          return std::unique_ptr<flutter::PlatformViewIOS>();
        }
        [delegate recreatePlatformViewsController];
        delegate.platformViewsController.taskRunner = [[FlutterFMLTaskRunner alloc]
            initWithTaskRunner:shell.GetTaskRunners().GetPlatformTaskRunner()];
        return std::make_unique<flutter::PlatformViewIOS>(shell, delegate.platformViewsController,
                                                          shell.GetTaskRunners(),
                                                          shell.GetIsGpuDisabledSyncSwitch());
      };

  flutter::Shell::CreateCallback<flutter::Rasterizer> on_create_rasterizer =
      [](flutter::Shell& shell) { return std::make_unique<flutter::Rasterizer>(shell); };

  // The platform and UI threads are always merged on iOS, so the UI task runner is the platform
  // thread's task runner.
  fml::RefPtr<fml::TaskRunner> platform_runner = fml::MessageLoop::GetCurrent().GetTaskRunner();
  flutter::TaskRunners task_runners(_threadLabel.UTF8String,                      // label
                                    platform_runner,                              // platform
                                    _threadHost->raster_thread->GetTaskRunner(),  // raster
                                    platform_runner,                              // ui
                                    _threadHost->io_thread->GetTaskRunner()       // io
  );

  // Create the shell. This is a blocking operation.
  return flutter::Shell::Create(
      /*platform_data=*/platformData,
      /*task_runners=*/task_runners,
      /*settings=*/settings,
      /*on_create_platform_view=*/on_create_platform_view,
      /*on_create_rasterizer=*/on_create_rasterizer,
      /*is_gpu_disabled=*/delegate.isGpuDisabled);
}

- (std::unique_ptr<flutter::Shell>)spawnShellFromBackend:(FlutterShell*)parent
                                        runConfiguration:(flutter::RunConfiguration)configuration
                                            initialRoute:(NSString*)initialRoute {
  FML_DCHECK(NSThread.isMainThread);
  FML_DCHECK(!_shell);
  FML_DCHECK(!_threadHost);
  FML_DCHECK(parent && parent->_shell);
  id<FlutterEngineBackendDelegate> delegate = self.delegate;
  FML_DCHECK(delegate);

  fml::WeakPtr<flutter::PlatformView> platform_view = parent->_shell->GetPlatformView();
  FML_DCHECK(platform_view);
  // Static-cast safe since this class always creates PlatformViewIOS instances.
  flutter::PlatformViewIOS* ios_platform_view =
      static_cast<flutter::PlatformViewIOS*>(platform_view.get());
  std::shared_ptr<flutter::IOSContext> context = ios_platform_view->GetIosContext();
  FML_DCHECK(context);

  // Lambda captures by pointers to ObjC objects are fine here because the
  // create call is synchronous.
  flutter::Shell::CreateCallback<flutter::PlatformView> on_create_platform_view =
      [delegate, context](flutter::Shell& shell) {
        [delegate recreatePlatformViewsController];
        delegate.platformViewsController.taskRunner = [[FlutterFMLTaskRunner alloc]
            initWithTaskRunner:shell.GetTaskRunners().GetPlatformTaskRunner()];
        return std::make_unique<flutter::PlatformViewIOS>(
            shell, context, delegate.platformViewsController, shell.GetTaskRunners());
      };

  flutter::Shell::CreateCallback<flutter::Rasterizer> on_create_rasterizer =
      [](flutter::Shell& shell) { return std::make_unique<flutter::Rasterizer>(shell); };

  std::string cppInitialRoute;
  if (initialRoute) {
    cppInitialRoute = [initialRoute UTF8String];
  }

  std::unique_ptr<flutter::Shell> shell = parent->_shell->Spawn(
      std::move(configuration), cppInitialRoute, on_create_platform_view, on_create_rasterizer);

  [self inheritSharedResourcesFromBackend:parent];
  return shell;
}

- (void)adoptShell:(std::unique_ptr<flutter::Shell>)shell {
  FML_DCHECK(shell);
  FML_DCHECK(!_shell);
  _shell = std::move(shell);
  [self adoptTaskRunners:_shell->GetTaskRunners()];
}

- (void)destroyShell {
  // The shell must be destroyed before the threads it posts to during teardown, and before the
  // task runner wrappers, which raster thread callbacks can read until the shell is gone.
  _shell.reset();
  [self destroyThreadHost];
  [self resetTaskRunners];
}

#pragma mark - Task runners

- (void)adoptTaskRunners:(const flutter::TaskRunners&)taskRunners {
  FML_DCHECK(!_platformTaskRunner && !_rasterTaskRunner);
  _platformTaskRunner =
      [[FlutterFMLTaskRunner alloc] initWithTaskRunner:taskRunners.GetPlatformTaskRunner()];
  _rasterTaskRunner =
      [[FlutterFMLTaskRunner alloc] initWithTaskRunner:taskRunners.GetRasterTaskRunner()];
}

- (void)resetTaskRunners {
  _platformTaskRunner = nil;
  _rasterTaskRunner = nil;
}

- (FlutterFMLTaskRunner*)uiTaskRunner {
  // The platform and UI threads are always merged on iOS.
  return _platformTaskRunner;
}

@end
