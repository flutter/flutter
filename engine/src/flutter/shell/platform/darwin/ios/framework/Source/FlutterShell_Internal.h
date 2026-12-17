// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERSHELL_INTERNAL_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERSHELL_INTERNAL_H_

#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterShell.h"

#include <memory>

#include "flutter/common/settings.h"
#include "flutter/common/task_runners.h"
#include "flutter/shell/common/platform_view.h"
#include "flutter/shell/common/run_configuration.h"
#include "flutter/shell/common/shell.h"
#include "flutter/shell/common/thread_host.h"
#include "flutter/shell/platform/darwin/ios/platform_view_ios.h"

NS_ASSUME_NONNULL_BEGIN

@interface FlutterShell ()

// The underlying C++ ThreadHost.
//
// Spawned engines return the same ThreadHost as the engine they were spawned
// from. null before creation and after destroyThreadHost.
@property(nonatomic, readonly, nullable) const flutter::ThreadHost* threadHost;

/// The underlying C++ Shell. Must only be called while `isShellRunning` is YES.
- (flutter::Shell&)shell;

/// The shell's platform view, or null before `adoptShell:` and after `destroyShell`.
- (nullable flutter::PlatformViewIOS*)platformView;

/// Creates the thread host, then the shell. Returns null if the shell could not be created.
///
/// Must be called on the main thread, which the shell adopts as its platform and UI thread.
/// `settings` is taken by value because the entrypoint is written into it. The returned shell is
/// not owned by this backend until it is passed to `adoptShell:`.
- (std::unique_ptr<flutter::Shell>)createShellWithSettings:(flutter::Settings)settings
                                              platformData:
                                                  (const flutter::PlatformData&)platformData
                                                entrypoint:(nullable NSString*)entrypoint
                                                libraryURI:(nullable NSString*)libraryURI;

/// Spawns a shell from `parent`, sharing its thread host, profiler, and IOSContext.
///
/// Must be called on the main thread. `parent` must have a running shell, and this backend must
/// not already own a shell or thread host. The returned shell is not owned by this backend until
/// it is passed to `adoptShell:`.
- (std::unique_ptr<flutter::Shell>)spawnShellFromBackend:(FlutterShell*)parent
                                        runConfiguration:(flutter::RunConfiguration)configuration
                                            initialRoute:(nullable NSString*)initialRoute;

/// Takes ownership of `shell` and creates the task runner wrappers from it.
///
/// This backend must not already own a shell.
- (void)adoptShell:(std::unique_ptr<flutter::Shell>)shell;

/// Creates the platform and raster task runner wrappers from `taskRunners`.
- (void)adoptTaskRunners:(const flutter::TaskRunners&)taskRunners;

/// Creates the raster, IO, and (in debug and profile modes) profiler threads, and adopts the
/// calling thread as the platform and UI thread.
///
/// Must be called on the main thread. Replaces any existing thread host.
- (void)createThreadHostWithLabelPrefix:(NSString*)labelPrefix;

/// Shares `backend`'s thread host and profiler with this backend. Used by spawned engines.
///
/// This backend must not already have a thread host.
- (void)inheritSharedResourcesFromBackend:(FlutterShell*)backend;

/// Releases the profiler, then the thread host.
///
/// The shell using these threads must be destroyed before calling this method.
- (void)destroyThreadHost;

/// Releases the task runner wrappers.
///
/// @see `adoptTaskRunners:`.
- (void)resetTaskRunners;

@end

NS_ASSUME_NONNULL_END

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERSHELL_INTERNAL_H_
