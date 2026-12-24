// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERVIEWRESPONDER_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERVIEWRESPONDER_H_

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/**
 * Protocol to send touch events, typically a `FlutterViewController`.
 */
@protocol FlutterViewResponder <NSObject>

@property(nonatomic, strong) UIView* view;

/**
 * See `-[UIResponder touchesBegan:withEvent:]`
 */
- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(nullable UIEvent*)event;

/**
 * See `-[UIResponder touchesMoved:withEvent:]`
 */
- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(nullable UIEvent*)event;

/**
 * See `-[UIResponder touchesEnded:withEvent:]`
 */
- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(nullable UIEvent*)event;

/**
 * See `-[UIResponder touchesCancelled:withEvent:]`
 */
- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(nullable UIEvent*)event;

/**
 * See `-[UIResponder touchesEstimatedPropertiesUpdated:]`
 */
- (void)touchesEstimatedPropertiesUpdated:(NSSet<UITouch*>*)touches;

/**
 * Send touches to the Flutter Engine while forcing the change type to be cancelled.
 * The `phase`s in `touches` are ignored.
 */
- (void)forceTouchesCancelled:(NSSet<UITouch*>*)touches;

/**
 * Returns YES if a platform view should accept the gesture started at specified location.
 * Returns NO otherwise. The touch location is with respect to flutter view's coordinate space.
 */
- (BOOL)platformViewShouldAcceptTouchAtTouchBeganLocation:(CGPoint)location;

@end
NS_ASSUME_NONNULL_END

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERVIEWRESPONDER_H_
