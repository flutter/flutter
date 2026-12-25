// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_MACOS_FRAMEWORK_SOURCE_FLUTTERTEXTINPUTPLUGIN_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_MACOS_FRAMEWORK_SOURCE_FLUTTERTEXTINPUTPLUGIN_H_

#import <Cocoa/Cocoa.h>

#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/macos/framework/Headers/FlutterViewController.h"

@class FlutterTextField;

/**
 * Delegate for FlutterTextInputPlugin. Implemented by FlutterEngine.
 */
@protocol FlutterTextInputPluginDelegate

/**
 * Returns the FlutterViewController for the given view identifier.
 */
- (FlutterViewController*)viewControllerForIdentifier:(FlutterViewIdentifier)viewIdentifier;

@end

#ifdef __cplusplus
extern "C" {
#endif
// NOLINTBEGIN(google-objc-function-naming)

/// A UTF-16 character range exchanged over FFI.
///
/// A negative `location` represents `NSNotFound` / an invalid range.
typedef struct {
  int64_t location;
  int64_t length;
} FlutterTextInputRange;

/// A rectangle in logical Flutter view coordinates (top-left origin) exchanged
/// over FFI.
typedef struct {
  double x;
  double y;
  double width;
  double height;
} FlutterTextInputRect;

/// Content type values matching `MacOSTextInputPlatform` in Dart.
typedef enum {
  kFlutterTextInputContentTypeNone = 0,
  kFlutterTextInputContentTypeUsername = 1,
  kFlutterTextInputContentTypePassword = 2,
  kFlutterTextInputContentTypeOneTimeCode = 3,
} FlutterTextInputContentType;

/// Synchronous `NSTextInputClient` callbacks invoked directly on the Dart
/// isolate via `NativeCallable.isolateLocal`.
///
/// All strings and character ranges are in UTF-16 code units.
typedef struct {
  /// Returns a newly allocated (calloc/malloc) UTF-16 code-unit buffer for
  /// `[location, location + length)`, writing the clamped range (whose
  /// `length` is the number of returned code units) to `out_actual_range`, or
  /// nullptr if out of bounds / detached. Caller frees the returned buffer.
  uint16_t* (*get_substring)(int64_t location,
                             int64_t length,
                             FlutterTextInputRange* out_actual_range);

  /// Writes the current selection range (UTF-16 code units) to `out_range`, or
  /// `location = -1` if invalid.
  void (*get_selected_range)(FlutterTextInputRange* out_range);

  /// Writes the current marked (composing) range (UTF-16 code units) to
  /// `out_range`, or `location = -1` if not composing.
  void (*get_marked_range)(FlutterTextInputRange* out_range);

  /// Writes the bounding rect in logical Flutter view coordinates (top-left
  /// origin) for `[location, location + length)` to `out_rect`. Returns false
  /// if unavailable.
  bool (*get_first_rect)(int64_t location, int64_t length, FlutterTextInputRect* out_rect);

  /// Inserts `text` (`text_length` UTF-16 code units), replacing document range
  /// `[replacement_location, replacement_location + replacement_length)` when
  /// `replacement_location >= 0` (`-1` represents `NSNotFound`).
  void (*insert_text)(const uint16_t* text,
                      int64_t text_length,
                      int64_t replacement_location,
                      int64_t replacement_length);

  /// Updates marked (composing) text (`text_length` UTF-16 code units).
  ///
  /// `selected_location` / `selected_length` are relative to the start of the
  /// marked text (`selected_location < 0` represents `NSNotFound`).
  /// `replacement_location` / `replacement_length` are in the full document
  /// (`replacement_location < 0` represents `NSNotFound`).
  void (*set_marked_text)(const uint16_t* text,
                          int64_t text_length,
                          int64_t selected_location,
                          int64_t selected_length,
                          int64_t replacement_location,
                          int64_t replacement_length);

  /// Commits/clears the current marked (composing) range.
  void (*unmark_text)(void);

  /// Dispatches an `NSResponder` selector name (`length` UTF-16 code units,
  /// including `insertNewline:`).
  void (*perform_selector)(const uint16_t* selector_name, int64_t length);
} FlutterTextInputCallbacks;

FLUTTER_DARWIN_EXPORT
void InternalFlutter_TextInput_Initialize(int64_t engine_id,
                                          const FlutterTextInputCallbacks* callbacks);

FLUTTER_DARWIN_EXPORT
void InternalFlutter_TextInput_Dispose(int64_t engine_id);

FLUTTER_DARWIN_EXPORT
void InternalFlutter_TextInput_Attach(int64_t engine_id,
                                      int64_t view_id,
                                      bool enable_autocomplete,
                                      int32_t content_type);

FLUTTER_DARWIN_EXPORT
void InternalFlutter_TextInput_Detach(int64_t engine_id);

FLUTTER_DARWIN_EXPORT
void InternalFlutter_TextInput_Show(int64_t engine_id);

FLUTTER_DARWIN_EXPORT
void InternalFlutter_TextInput_Hide(int64_t engine_id);

FLUTTER_DARWIN_EXPORT
void InternalFlutter_TextInput_UpdateConfig(int64_t engine_id,
                                            bool enable_autocomplete,
                                            int32_t content_type);

FLUTTER_DARWIN_EXPORT
void InternalFlutter_TextInput_DiscardMarkedText(int64_t engine_id);

// NOLINTEND(google-objc-function-naming)
#ifdef __cplusplus
}
#endif

/**
 * Minimal synchronous FFI bridge between AppKit's `NSTextInputClient` and
 * Dart's `MacOSTextInputPlatform`.
 *
 * All text, selection, composing, delta, and geometry state lives in Dart.
 */
@interface FlutterTextInputPlugin : NSTextView

/**
 * The NSTextField that currently has this plugin as its field editor.
 *
 * Must be nil if accessibility is off.
 */
@property(nonatomic, weak) FlutterTextField* client;

@property(nonatomic, readonly, weak) FlutterViewController* currentViewController;

- (instancetype)initWithDelegate:(id<FlutterTextInputPluginDelegate>)delegate;

- (BOOL)isFirstResponder;

- (BOOL)handleKeyEvent:(NSEvent*)event;

@end

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_MACOS_FRAMEWORK_SOURCE_FLUTTERTEXTINPUTPLUGIN_H_
