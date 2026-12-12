// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERVIEWCONTROLLER_INTERNAL_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERVIEWCONTROLLER_INTERNAL_H_

#import "flutter/shell/platform/darwin/ios/framework/Headers/FlutterViewController.h"

#import "flutter/shell/platform/darwin/ios/InternalFlutterSwift/InternalFlutterSwift.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterKeySecondaryResponder.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterKeyboardManager.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterRestorationPlugin.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterTextInputPlugin.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterViewResponder.h"

@class FlutterPlatformViewsController;

FLUTTER_DARWIN_EXPORT
// NOLINTNEXTLINE(readability-identifier-naming)
extern NSNotificationName const FlutterViewControllerWillDealloc;

FLUTTER_DARWIN_EXPORT
// NOLINTNEXTLINE(readability-identifier-naming)
extern NSNotificationName const FlutterViewControllerHideHomeIndicator;

FLUTTER_DARWIN_EXPORT
// NOLINTNEXTLINE(readability-identifier-naming)
extern NSNotificationName const FlutterViewControllerShowHomeIndicator;

@interface FlutterViewController () <FlutterViewResponder>

@property(nonatomic, readonly) BOOL isPresentingViewController;
@property(nonatomic, readonly) BOOL isVoiceOverRunning;
@property(nonatomic, strong) FlutterKeyboardManager* keyboardManager;
@property(nonatomic, strong) id<FlutterKeyboardInsetManagerProtocol> keyboardInsetManager;
@property(nonatomic, readwrite) NSString* applicationLocale;

/**
 * @brief Whether the status bar is preferred hidden.
 *
 *        This overrides the |UIViewController:prefersStatusBarHidden|.
 *        This is ignored when `UIViewControllerBasedStatusBarAppearance` in info.plist
 *        of the app project is `false`.
 */
@property(nonatomic, assign, readwrite) BOOL prefersStatusBarHidden;

/**
 * @brief How much of the top safe area inset the status bar accounts for, sampled on
 *        iOS 26.0/26.0.1 while the status bar is visible.
 *
 *        On iOS 26.0 and 26.0.1, UIKit no longer reduces safeAreaInsets.top when the status
 *        bar is hidden. |setViewportMetricsPaddings| subtracts this value to correct the
 *        stale inset. It is 0 where the status bar is not the sole contributor to the inset,
 *        such as on notch/Dynamic Island devices. Unused on iOS 26.1+, where UIKit updates
 *        safeAreaInsets.top correctly again. Exposed for unit testing.
 */
@property(nonatomic, assign, readwrite) CGFloat statusBarInset;

@property(nonatomic, readonly) FlutterPlatformViewsController* platformViewsController;

@property(nonatomic, strong) FlutterAccessibilityFeatures* accessibilityFeatures;

@property(nonatomic, strong) FlutterDisplayLinkManager* displayLinkManager;

- (FlutterRestorationPlugin*)restorationPlugin;
- (FlutterTextInputPlugin*)textInputPlugin;

// Accepts keypress events, and then calls |nextAction| if the event was not
// handled.
- (void)handlePressEvent:(FlutterUIPressProxy*)press
              nextAction:(void (^)())nextAction API_AVAILABLE(ios(13.4));
- (void)addInternalPlugins;
- (void)deregisterNotifications;

- (BOOL)supportsShowingSystemContextMenu;
- (BOOL)stateIsActive;
- (BOOL)stateIsForeground;
- (BOOL)stateIsBackground;

/**
 * Writes display features into the viewport metrics and sends them to the
 * engine. `features` is in logical pixels; this method scales it by the current
 * device pixel ratio. Sending is skipped when nothing changed.
 *
 * Exposed so the path from features to metrics can be tested without the hinge
 * hardware.
 */
- (void)applyDisplayFeatures:(FlutterDisplayFeatureList*)features;

/**
 * Determines whether a UIScene notification should be handled by this view controller.
 *
 * In multi-scene environments (such as iPadOS split view, macOS Catalyst multi-window, or App
 * Extensions), multiple UIWindowScene instances can exist in the same process space. Because the
 * scene observers register to listen for all targets, they may receive lifecycle notifications
 * from unrelated auxiliary or secondary scenes.
 *
 * @param notification The UIScene notification containing the transitioning UIScene in its object.
 * @return YES if the notification matches this view controller's scene context.
 *         NO if it originates from an unrelated scene and should be ignored.
 */
- (BOOL)shouldHandleSceneNotification:(NSNotification*)notification API_AVAILABLE(ios(13.0));
@end

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERVIEWCONTROLLER_INTERNAL_H_
