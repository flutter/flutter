// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERSHELL_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERSHELL_H_

#import <Foundation/Foundation.h>

@class FlutterFMLTaskRunner;
@class FlutterPlatformViewsController;

NS_ASSUME_NONNULL_BEGIN

/// Callbacks the engine backend uses to reach engine-owned state while creating a shell.
///
/// Implemented by `FlutterEngine`. Named for the role rather than for the shell because the
/// embedder-API-backed backend will need the same callbacks.
@protocol FlutterEngineBackendDelegate <NSObject>

/// The label prefix used to name this engine's threads.
@property(nonatomic, readonly, copy) NSString* labelPrefix;

/// Whether the GPU is currently unavailable. Read when the shell is created, never cached.
@property(nonatomic, readonly) BOOL isGpuDisabled;

/// The engine's platform views controller.
@property(nonatomic, readonly) FlutterPlatformViewsController* platformViewsController;

/// Replaces the engine's platform views controller with a new instance.
- (void)recreatePlatformViewsController;

@end

/// The shell-backed implementation of the engine backend.
@interface FlutterShell : NSObject

- (instancetype)init NS_DESIGNATED_INITIALIZER;

/// The engine this backend creates shells for.
@property(nonatomic, weak, nullable) id<FlutterEngineBackendDelegate> delegate;

/// Whether this backend currently owns a shell.
///
/// NO before `adoptShell:` and after `destroyShell`. A failed shell creation leaves this NO.
@property(nonatomic, readonly) BOOL isShellRunning;

/// The label used for this backend's threads and task runners, or nil before a thread host
/// exists.
@property(nonatomic, readonly, copy, nullable) NSString* threadLabel;

/// The task runner for the platform thread (iOS main thread), or nil before task runners are
/// adopted and after `resetTaskRunners`.
@property(nonatomic, readonly, nullable) FlutterFMLTaskRunner* platformTaskRunner;

/// The task runner for the UI thread, where framework code runs, or nil before task runners are
/// adopted and after `resetTaskRunners`.
///
/// The platform and UI threads are always merged on iOS, so this is the platform task runner.
@property(nonatomic, readonly, nullable) FlutterFMLTaskRunner* uiTaskRunner;

/// The task runner for the raster thread, where GPU rasterisation commands are issued, or nil
/// before task runners are adopted and after `resetTaskRunners`.
@property(nonatomic, readonly, nullable) FlutterFMLTaskRunner* rasterTaskRunner;

/// Creates the raster, IO, and (in debug and profile modes) profiler threads, and adopts the
/// calling thread as the platform and UI thread.
///
/// Must be called on the main thread. Replaces any existing thread host.
- (void)createThreadHostWithLabelPrefix:(NSString*)labelPrefix;

/// Shares `shell`'s thread host and profiler with this backend. Used by spawned engines.
///
/// This backend must not already have a thread host.
- (void)inheritThreadHostFromShell:(FlutterShell*)shell;

/// Starts the sampling profiler if the runtime mode supports it.
- (void)startProfilerIfEnabled;

/// Releases the profiler, then the thread host.
///
/// The shell using these threads must be destroyed before calling this method.
- (void)destroyThreadHost;

/// Releases the task runner wrappers, destroys the shell, then the profiler and thread host.
///
/// Safe to call without a shell: any existing thread host (e.g. left by a failed shell creation) is
/// still torn down. The shell must be destroyed before the threads it posts to during teardown, so
/// callers should use this rather than `destroyThreadHost` once a shell exists.
///
/// @see `createShellWithSettings:platformData:entrypoint:libraryURI:` and `adoptShell:` in
/// FlutterShell_Internal.h.
- (void)destroyShell;

/// Releases the task runner wrappers.
///
/// @see `adoptTaskRunners:` in FlutterShell_Internal.h.
- (void)resetTaskRunners;

@end

NS_ASSUME_NONNULL_END

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERSHELL_H_
