// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import <Foundation/Foundation.h>
#import <XCTest/XCTest.h>

#include "flutter/fml/logging.h"
#include "flutter/fml/message_loop.h"
#include "flutter/fml/synchronization/sync_switch.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/runtime/dart_vm_lifecycle.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterDartProject_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterFMLTaskRunner+FML.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterFMLTaskRunner.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPlatformViewsController.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterShell.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterShell_Internal.h"

FLUTTER_ASSERT_ARC

namespace {

// Builds the same task runner configuration as FlutterEngine: the current (platform) thread is also
// the UI thread, and the raster and IO threads come from the thread host.
flutter::TaskRunners MakeTaskRunners(FlutterShell* shell) {
  fml::RefPtr<fml::TaskRunner> platform_runner = fml::MessageLoop::GetCurrent().GetTaskRunner();
  return flutter::TaskRunners(shell.threadLabel.UTF8String,                      // label
                              platform_runner,                                   // platform
                              shell.threadHost->raster_thread->GetTaskRunner(),  // raster
                              platform_runner,                                   // ui
                              shell.threadHost->io_thread->GetTaskRunner()       // io
  );
}

}  // namespace

/// Stands in for FlutterEngine so the backend can be tested without one.
@interface FakeBackendDelegate : NSObject <FlutterEngineBackendDelegate>
@property(nonatomic, copy) NSString* labelPrefix;
@property(nonatomic) BOOL isGpuDisabled;
@property(nonatomic, strong) FlutterPlatformViewsController* platformViewsController;
@property(nonatomic) NSUInteger recreateCount;
@property(nonatomic, readonly) NSMutableArray<NSString*>* callLog;
@end

@implementation FakeBackendDelegate

- (instancetype)init {
  self = [super init];
  if (self) {
    _labelPrefix = @"foo";
    _callLog = [[NSMutableArray alloc] init];
  }
  return self;
}

- (NSString*)labelPrefix {
  [_callLog addObject:@"labelPrefix"];
  return _labelPrefix;
}

- (BOOL)isGpuDisabled {
  [_callLog addObject:@"isGpuDisabled"];
  return _isGpuDisabled;
}

- (FlutterPlatformViewsController*)platformViewsController {
  [_callLog addObject:@"platformViewsController"];
  return _platformViewsController;
}

- (void)recreatePlatformViewsController {
  [_callLog addObject:@"recreatePlatformViewsController"];
  _platformViewsController = [[FlutterPlatformViewsController alloc] init];
  _recreateCount++;
}

@end

@interface FlutterShellTest : XCTestCase
@end

@implementation FlutterShellTest

- (void)testInitialState {
  FlutterShell* shell = [[FlutterShell alloc] init];
  XCTAssertEqual(shell.threadHost, nullptr);
  XCTAssertNil(shell.threadLabel);
  XCTAssertNil(shell.platformTaskRunner);
  XCTAssertNil(shell.uiTaskRunner);
  XCTAssertNil(shell.rasterTaskRunner);
  XCTAssertFalse(shell.isShellRunning);
  XCTAssertEqual(shell.platformView, nullptr);
  XCTAssertNil(shell.delegate);
}

- (void)testCreateThreadHost {
  FlutterShell* shell = [[FlutterShell alloc] init];
  [shell createThreadHostWithLabelPrefix:@"foo"];

  const flutter::ThreadHost* threadHost = shell.threadHost;
  XCTAssertNotEqual(threadHost, nullptr);
  XCTAssertNotNil(shell.threadLabel);
  XCTAssertTrue([shell.threadLabel hasPrefix:@"foo."]);
  XCTAssertEqualObjects(@(threadHost->name_prefix.c_str()), shell.threadLabel);
  XCTAssertNotEqual(threadHost->raster_thread.get(), nullptr);
  XCTAssertNotEqual(threadHost->io_thread.get(), nullptr);
  XCTAssertEqual(threadHost->ui_thread.get(), nullptr);

  [shell destroyThreadHost];
}

- (void)testProfilerThreadMatchesRuntimeMode {
  FlutterShell* shell = [[FlutterShell alloc] init];
  [shell createThreadHostWithLabelPrefix:@"foo"];

#if (FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_DEBUG) || \
    (FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_PROFILE)
  XCTAssertNotEqual(shell.threadHost->profiler_thread.get(), nullptr);
#else
  XCTAssertEqual(shell.threadHost->profiler_thread.get(), nullptr);
#endif

  [shell destroyThreadHost];
}

- (void)testBackendsGetDistinctLabels {
  FlutterShell* shell1 = [[FlutterShell alloc] init];
  FlutterShell* shell2 = [[FlutterShell alloc] init];
  [shell1 createThreadHostWithLabelPrefix:@"foo"];
  [shell2 createThreadHostWithLabelPrefix:@"foo"];

  XCTAssertNotEqualObjects(shell1.threadLabel, shell2.threadLabel);

  [shell1 destroyThreadHost];
  [shell2 destroyThreadHost];
}

- (void)testDestroyThreadHostIsIdempotent {
  FlutterShell* shell = [[FlutterShell alloc] init];
  [shell createThreadHostWithLabelPrefix:@"foo"];
  XCTAssertNotEqual(shell.threadHost, nullptr);
  XCTAssertNotNil(shell.threadLabel);

  [shell destroyThreadHost];
  XCTAssertEqual(shell.threadHost, nullptr);
  XCTAssertNil(shell.threadLabel);

  [shell destroyThreadHost];
  XCTAssertEqual(shell.threadHost, nullptr);
  XCTAssertNil(shell.threadLabel);
}

- (void)testInheritSharedResourcesSharesLifetime {
  FlutterShell* parent = [[FlutterShell alloc] init];
  [parent createThreadHostWithLabelPrefix:@"foo"];

  FlutterShell* child = [[FlutterShell alloc] init];
  [child inheritSharedResourcesFromBackend:parent];

  XCTAssertEqual(child.threadHost, parent.threadHost);
  XCTAssertEqualObjects(child.threadLabel, parent.threadLabel);

  [parent destroyThreadHost];
  XCTAssertEqual(parent.threadHost, nullptr);
  XCTAssertNotEqual(child.threadHost, nullptr);

  fml::AutoResetWaitableEvent latch;
  child.threadHost->raster_thread->GetTaskRunner()->PostTask([&latch]() { latch.Signal(); });
  latch.Wait();

  [child destroyThreadHost];
}

- (void)testDestroyStopsProfilerBeforeJoiningThread {
  // Ensure a VM has been created since the profiler names its thread via the VM.
  flutter::DartVMRef vm = flutter::DartVMRef::Create(FLTDefaultSettingsForBundle());
  XCTAssertTrue(vm);

  FlutterShell* shell = [[FlutterShell alloc] init];
  [shell createThreadHostWithLabelPrefix:@"foo"];
  [shell startProfilerIfEnabled];
  [shell destroyThreadHost];
  XCTAssertEqual(shell.threadHost, nullptr);
}

- (void)testAdoptTaskRunners {
  FlutterShell* shell = [[FlutterShell alloc] init];
  [shell createThreadHostWithLabelPrefix:@"foo"];
  flutter::TaskRunners taskRunners = MakeTaskRunners(shell);
  [shell adoptTaskRunners:taskRunners];

  // The wrappers wrap the runners that were passed in.
  XCTAssertNotNil(shell.platformTaskRunner);
  XCTAssertNotNil(shell.rasterTaskRunner);
  XCTAssertEqual(shell.platformTaskRunner.taskRunner, taskRunners.GetPlatformTaskRunner());
  XCTAssertEqual(shell.rasterTaskRunner.taskRunner, taskRunners.GetRasterTaskRunner());

  // The platform and UI threads are always merged on iOS.
  XCTAssertEqual(shell.uiTaskRunner, shell.platformTaskRunner);

  // The platform and raster threads are not merged on iOS.
  XCTAssertNotEqual(shell.rasterTaskRunner, shell.platformTaskRunner);

  [shell resetTaskRunners];
  [shell destroyThreadHost];
}

- (void)testResetTaskRunners {
  FlutterShell* shell = [[FlutterShell alloc] init];
  [shell createThreadHostWithLabelPrefix:@"foo"];
  [shell adoptTaskRunners:MakeTaskRunners(shell)];
  XCTAssertNotNil(shell.platformTaskRunner);
  XCTAssertNotNil(shell.uiTaskRunner);
  XCTAssertNotNil(shell.rasterTaskRunner);

  [shell resetTaskRunners];
  XCTAssertNil(shell.platformTaskRunner);
  XCTAssertNil(shell.uiTaskRunner);
  XCTAssertNil(shell.rasterTaskRunner);

  // Resetting again is a no-op.
  [shell resetTaskRunners];
  XCTAssertNil(shell.platformTaskRunner);
  XCTAssertNil(shell.uiTaskRunner);
  XCTAssertNil(shell.rasterTaskRunner);

  [shell destroyThreadHost];
}

#pragma mark - Shell

- (void)testCreateAndAdoptShell {
  FakeBackendDelegate* delegate = [[FakeBackendDelegate alloc] init];
  FlutterShell* shell = [[FlutterShell alloc] init];
  shell.delegate = delegate;

  std::unique_ptr<flutter::Shell> created =
      [shell createShellWithSettings:FLTDefaultSettingsForBundle()
                        platformData:flutter::PlatformData()
                          entrypoint:nil
                          libraryURI:nil];
  XCTAssertNotEqual(created.get(), nullptr);

  // Creation sets up the thread host and the platform views controller, but the backend does not
  // own the shell until it is adopted.
  XCTAssertNotEqual(shell.threadHost, nullptr);
  XCTAssertTrue([shell.threadLabel hasPrefix:@"foo."]);
  XCTAssertEqual(delegate.recreateCount, 1u);
  XCTAssertNotNil(delegate.platformViewsController.taskRunner);
  XCTAssertFalse(shell.isShellRunning);
  XCTAssertEqual(shell.platformView, nullptr);
  XCTAssertNil(shell.platformTaskRunner);

  flutter::Shell* raw = created.get();
  [shell adoptShell:std::move(created)];
  XCTAssertTrue(shell.isShellRunning);
  XCTAssertEqual(&shell.shell, raw);
  XCTAssertNotEqual(shell.platformView, nullptr);
  XCTAssertNotNil(shell.platformTaskRunner);
  XCTAssertNotNil(shell.rasterTaskRunner);

  [shell destroyShell];
  XCTAssertFalse(shell.isShellRunning);
  XCTAssertEqual(shell.platformView, nullptr);
  XCTAssertEqual(shell.threadHost, nullptr);
  XCTAssertNil(shell.threadLabel);
  XCTAssertNil(shell.platformTaskRunner);
  XCTAssertNil(shell.uiTaskRunner);
  XCTAssertNil(shell.rasterTaskRunner);
}

- (void)testCreateShellSetsEntrypoint {
  FakeBackendDelegate* delegate = [[FakeBackendDelegate alloc] init];
  FlutterShell* shell = [[FlutterShell alloc] init];
  shell.delegate = delegate;

  // No entrypoint: defaults to main in main.dart.
  [shell adoptShell:[shell createShellWithSettings:FLTDefaultSettingsForBundle()
                                      platformData:flutter::PlatformData()
                                        entrypoint:nil
                                        libraryURI:nil]];
  XCTAssertEqual(shell.shell.GetSettings().advisory_script_entrypoint, "main");
  XCTAssertEqual(shell.shell.GetSettings().advisory_script_uri, "main.dart");
  [shell destroyShell];

  // Entrypoint only: defaults the library to main.dart.
  [shell adoptShell:[shell createShellWithSettings:FLTDefaultSettingsForBundle()
                                      platformData:flutter::PlatformData()
                                        entrypoint:@"foo"
                                        libraryURI:nil]];
  XCTAssertEqual(shell.shell.GetSettings().advisory_script_entrypoint, "foo");
  XCTAssertEqual(shell.shell.GetSettings().advisory_script_uri, "main.dart");
  [shell destroyShell];

  // Entrypoint and library.
  [shell adoptShell:[shell createShellWithSettings:FLTDefaultSettingsForBundle()
                                      platformData:flutter::PlatformData()
                                        entrypoint:@"foo"
                                        libraryURI:@"bar.dart"]];
  XCTAssertEqual(shell.shell.GetSettings().advisory_script_entrypoint, "foo");
  XCTAssertEqual(shell.shell.GetSettings().advisory_script_uri, "bar.dart");
  [shell destroyShell];
}

- (void)testCreateShellReadsGpuStateFromDelegate {
  FakeBackendDelegate* delegate = [[FakeBackendDelegate alloc] init];
  delegate.isGpuDisabled = YES;
  FlutterShell* shell = [[FlutterShell alloc] init];
  shell.delegate = delegate;

  [shell adoptShell:[shell createShellWithSettings:FLTDefaultSettingsForBundle()
                                      platformData:flutter::PlatformData()
                                        entrypoint:nil
                                        libraryURI:nil]];
  XCTAssertTrue(shell.isShellRunning);

  BOOL gpuDisabled = NO;
  shell.shell.GetIsGpuDisabledSyncSwitch()->Execute(
      fml::SyncSwitch::Handlers().SetIfTrue([&] { gpuDisabled = YES; }).SetIfFalse([&] {
        gpuDisabled = NO;
      }));
  XCTAssertTrue(gpuDisabled);

  [shell destroyShell];
}

- (void)testDestroyShellWithoutShell {
  FlutterShell* shell = [[FlutterShell alloc] init];
  [shell destroyShell];
  XCTAssertFalse(shell.isShellRunning);
  XCTAssertEqual(shell.threadHost, nullptr);

  [shell createThreadHostWithLabelPrefix:@"foo"];
  XCTAssertNotEqual(shell.threadHost, nullptr);
  // A thread host without a shell (e.g. after a failed shell creation) is still torn down.
  [shell destroyShell];
  XCTAssertEqual(shell.threadHost, nullptr);
}

// Checks releasing a backend that owns a running shell without calling -destroyShell doesn't
// deadlock. ~Shell waits for tasks it posts to the raster and IO threads, so the shell must be
// destroyed before the thread host.
- (void)testDeallocatedWithRunningShell {
  dispatch_block_t watchdog = dispatch_block_create(static_cast<dispatch_block_flags_t>(0), ^{
    FML_LOG(FATAL) << "Releasing a FlutterShell with a running shell deadlocked. Check that "
                      "FlutterShell destroys _shell before _threadHost.";
  });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(30 * NSEC_PER_SEC)),
                 dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), watchdog);

  __weak FlutterShell* weakShell = nil;
  FakeBackendDelegate* delegate = [[FakeBackendDelegate alloc] init];
  @autoreleasepool {
    FlutterShell* shell = [[FlutterShell alloc] init];
    shell.delegate = delegate;
    [shell adoptShell:[shell createShellWithSettings:FLTDefaultSettingsForBundle()
                                        platformData:flutter::PlatformData()
                                          entrypoint:nil
                                          libraryURI:nil]];
    XCTAssertTrue(shell.isShellRunning);
    weakShell = shell;
  }
  dispatch_block_cancel(watchdog);

  XCTAssertNil(weakShell);
}

- (void)testSpawnShellSharesResources {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];

  FakeBackendDelegate* parentDelegate = [[FakeBackendDelegate alloc] init];
  FlutterShell* parent = [[FlutterShell alloc] init];
  parent.delegate = parentDelegate;
  [parent adoptShell:[parent createShellWithSettings:project.settings
                                        platformData:project.defaultPlatformData
                                          entrypoint:nil
                                          libraryURI:nil]];
  parent.shell.RunEngine([project runConfiguration]);

  FakeBackendDelegate* childDelegate = [[FakeBackendDelegate alloc] init];
  FlutterShell* child = [[FlutterShell alloc] init];
  child.delegate = childDelegate;
  std::unique_ptr<flutter::Shell> spawned = [child spawnShellFromBackend:parent
                                                        runConfiguration:[project runConfiguration]
                                                            initialRoute:nil];
  XCTAssertNotEqual(spawned.get(), nullptr);

  XCTAssertEqual(child.threadHost, parent.threadHost);
  XCTAssertEqualObjects(child.threadLabel, parent.threadLabel);
  XCTAssertEqual(childDelegate.recreateCount, 1u);
  XCTAssertNotNil(childDelegate.platformViewsController.taskRunner);
  XCTAssertFalse(child.isShellRunning);

  [child adoptShell:std::move(spawned)];
  XCTAssertTrue(child.isShellRunning);
  XCTAssertNotEqual(child.platformView, nullptr);
  XCTAssertEqual(child.platformView->GetIosContext().get(),
                 parent.platformView->GetIosContext().get());
  XCTAssertNotNil(child.platformTaskRunner);
  XCTAssertNotNil(child.rasterTaskRunner);

  [child destroyShell];
  [parent destroyShell];
}

- (void)testSpawnedShellSurvivesParentDestruction {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];

  FakeBackendDelegate* parentDelegate = [[FakeBackendDelegate alloc] init];
  FlutterShell* parent = [[FlutterShell alloc] init];
  parent.delegate = parentDelegate;
  [parent adoptShell:[parent createShellWithSettings:project.settings
                                        platformData:project.defaultPlatformData
                                          entrypoint:nil
                                          libraryURI:nil]];
  parent.shell.RunEngine([project runConfiguration]);

  FakeBackendDelegate* childDelegate = [[FakeBackendDelegate alloc] init];
  FlutterShell* child = [[FlutterShell alloc] init];
  child.delegate = childDelegate;
  [child adoptShell:[child spawnShellFromBackend:parent
                                runConfiguration:[project runConfiguration]
                                    initialRoute:nil]];

  [parent destroyShell];
  XCTAssertFalse(parent.isShellRunning);
  XCTAssertEqual(parent.threadHost, nullptr);

  XCTAssertTrue(child.isShellRunning);
  XCTAssertNotEqual(child.threadHost, nullptr);
  XCTAssertNotEqual(child.platformView, nullptr);
  XCTAssertNotEqual(child.platformView->GetIosContext().get(), nullptr);

  fml::AutoResetWaitableEvent latch;
  child.threadHost->raster_thread->GetTaskRunner()->PostTask([&latch]() { latch.Signal(); });
  latch.Wait();

  [child destroyShell];
  XCTAssertFalse(child.isShellRunning);
  XCTAssertEqual(child.threadHost, nullptr);
}

- (void)testDestroyShellIsIdempotent {
  FakeBackendDelegate* delegate = [[FakeBackendDelegate alloc] init];
  FlutterShell* shell = [[FlutterShell alloc] init];
  shell.delegate = delegate;
  [shell adoptShell:[shell createShellWithSettings:FLTDefaultSettingsForBundle()
                                      platformData:flutter::PlatformData()
                                        entrypoint:nil
                                        libraryURI:nil]];
  XCTAssertTrue(shell.isShellRunning);

  [shell destroyShell];
  XCTAssertFalse(shell.isShellRunning);
  XCTAssertEqual(shell.platformView, nullptr);
  XCTAssertEqual(shell.threadHost, nullptr);
  XCTAssertNil(shell.threadLabel);
  XCTAssertNil(shell.platformTaskRunner);
  XCTAssertNil(shell.uiTaskRunner);
  XCTAssertNil(shell.rasterTaskRunner);

  // Calling destroyShell a second time is a no-op.
  [shell destroyShell];
  XCTAssertFalse(shell.isShellRunning);
  XCTAssertEqual(shell.platformView, nullptr);
  XCTAssertEqual(shell.threadHost, nullptr);
  XCTAssertNil(shell.threadLabel);
  XCTAssertNil(shell.platformTaskRunner);
  XCTAssertNil(shell.uiTaskRunner);
  XCTAssertNil(shell.rasterTaskRunner);
}

- (void)testCreateShellDelegateCallbackOrdering {
  FakeBackendDelegate* delegate = [[FakeBackendDelegate alloc] init];
  FlutterShell* shell = [[FlutterShell alloc] init];
  shell.delegate = delegate;

  std::unique_ptr<flutter::Shell> created =
      [shell createShellWithSettings:FLTDefaultSettingsForBundle()
                        platformData:flutter::PlatformData()
                          entrypoint:nil
                          libraryURI:nil];
  XCTAssertNotEqual(created.get(), nullptr);

  // labelPrefix and isGpuDisabled are read before Shell::Create invokes on_create_platform_view,
  // which must recreate the controller before reading platformViewsController.
  NSUInteger labelIndex = [delegate.callLog indexOfObject:@"labelPrefix"];
  NSUInteger gpuIndex = [delegate.callLog indexOfObject:@"isGpuDisabled"];
  NSUInteger recreateIndex = [delegate.callLog indexOfObject:@"recreatePlatformViewsController"];
  NSUInteger controllerIndex = [delegate.callLog indexOfObject:@"platformViewsController"];
  XCTAssertNotEqual(labelIndex, NSNotFound);
  XCTAssertNotEqual(gpuIndex, NSNotFound);
  XCTAssertNotEqual(recreateIndex, NSNotFound);
  XCTAssertNotEqual(controllerIndex, NSNotFound);
  XCTAssertLessThan(labelIndex, recreateIndex);
  XCTAssertLessThan(gpuIndex, recreateIndex);
  XCTAssertLessThan(recreateIndex, controllerIndex);

  [shell adoptShell:std::move(created)];
  [shell destroyShell];
}

- (void)testTaskRunnerLifetime {
  FakeBackendDelegate* delegate = [[FakeBackendDelegate alloc] init];
  FlutterShell* shell = [[FlutterShell alloc] init];
  shell.delegate = delegate;

  __weak FlutterFMLTaskRunner* weakPlatformRunner = nil;
  __weak FlutterFMLTaskRunner* weakRasterRunner = nil;
  @autoreleasepool {
    [shell adoptShell:[shell createShellWithSettings:FLTDefaultSettingsForBundle()
                                        platformData:flutter::PlatformData()
                                          entrypoint:nil
                                          libraryURI:nil]];
    weakPlatformRunner = shell.platformTaskRunner;
    weakRasterRunner = shell.rasterTaskRunner;
    XCTAssertNotNil(weakPlatformRunner);
    XCTAssertNotNil(weakRasterRunner);

    fml::AutoResetWaitableEvent proceed;
    fml::AutoResetWaitableEvent* proceedPtr = &proceed;
    __block BOOL wrapperSetDuringTeardown = NO;
    [shell.rasterTaskRunner postTask:^{
      proceedPtr->Wait();
      wrapperSetDuringTeardown = shell.rasterTaskRunner != nil;
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),
                   dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
                     proceedPtr->Signal();
                   });

    [shell destroyShell];
    XCTAssertTrue(wrapperSetDuringTeardown);
  }

  XCTAssertNil(weakPlatformRunner);
  XCTAssertNil(weakRasterRunner);
}

@end
