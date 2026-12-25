// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterTextInputPlugin.h"

#import <Foundation/Foundation.h>
#import <objc/message.h>

#include <algorithm>
#include <cstdlib>
#include <vector>

#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterEngine_Internal.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterViewController_Internal.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/NSView+ClipsToBounds.h"

FLUTTER_ASSERT_ARC

@interface NSEvent (KeyEquivalentMarker)
- (void)markAsKeyEquivalent;
- (BOOL)isKeyEquivalent;
@end

@implementation NSEvent (KeyEquivalentMarker)

static char markerKey;

- (void)markAsKeyEquivalent {
  objc_setAssociatedObject(self, &markerKey, @true, OBJC_ASSOCIATION_RETAIN);
}

- (BOOL)isKeyEquivalent {
  return [objc_getAssociatedObject(self, &markerKey) boolValue] == YES;
}

@end

@interface FlutterTextInputPlugin () {
  NSTextInputContext* _textInputContext;
  __weak id<FlutterTextInputPluginDelegate> _delegate;
  __weak FlutterViewController* _currentViewController;
  __weak FlutterViewController* _originalViewController;

  BOOL _shown;
  BOOL _eventProducedOutput;
  uint64_t _previouslyPressedFlags;

  FlutterTextInputCallbacks _callbacks;
}
@end

@implementation FlutterTextInputPlugin

- (instancetype)initWithDelegate:(id<FlutterTextInputPluginDelegate>)delegate {
  self = [super initWithFrame:NSZeroRect];
  if (self != nil) {
    self.clipsToBounds = YES;
    _delegate = delegate;
    __unsafe_unretained FlutterTextInputPlugin* unsafeSelf = self;
    _textInputContext = [[NSTextInputContext alloc] initWithClient:unsafeSelf];
  }
  return self;
}

- (BOOL)isFirstResponder {
  return _currentViewController.viewLoaded &&
         [_currentViewController.view.window firstResponder] == self;
}

- (void)resignAndRemoveFromSuperview {
  if (self.superview != nil) {
    [self.window makeFirstResponder:_currentViewController.flutterView];
    [self removeFromSuperview];
  }
}

- (BOOL)handleKeyEvent:(NSEvent*)event {
  if (event.type == NSEventTypeKeyUp ||
      (event.type == NSEventTypeFlagsChanged && event.modifierFlags < _previouslyPressedFlags)) {
    return NO;
  }
  _previouslyPressedFlags = event.modifierFlags;
  if (!_shown) {
    return NO;
  }

  _eventProducedOutput = NO;
  BOOL res = [_textInputContext handleEvent:event];

  bool isNavigation = (event.modifierFlags & NSEventModifierFlagFunction) &&
                      (event.modifierFlags & NSEventModifierFlagNumericPad);
  if (event.isKeyEquivalent && !(isNavigation && self.hasMarkedText) && !_eventProducedOutput) {
    return NO;
  }
  return res;
}

#pragma mark - FFI Control

- (void)initializeWithCallbacks:(FlutterTextInputCallbacks)callbacks {
  _callbacks = callbacks;
}

- (void)dispose {
  [self resignAndRemoveFromSuperview];
  [_textInputContext discardMarkedText];
  _callbacks = {};
  _currentViewController = nil;
  _originalViewController = nil;
  _shown = NO;
}

- (void)applyConfigWithAutocomplete:(BOOL)enableAutocomplete contentType:(int32_t)contentType {
  self.automaticTextCompletionEnabled = enableAutocomplete;
  if (@available(macOS 11.0, *)) {
    switch (contentType) {
      case kFlutterTextInputContentTypeUsername:
        self.contentType = NSTextContentTypeUsername;
        break;
      case kFlutterTextInputContentTypePassword:
        self.contentType = NSTextContentTypePassword;
        break;
      case kFlutterTextInputContentTypeOneTimeCode:
        self.contentType = NSTextContentTypeOneTimeCode;
        break;
      default:
        self.contentType = nil;
        break;
    }
  }
}

- (void)attachForViewId:(FlutterViewIdentifier)viewId
     enableAutocomplete:(BOOL)enableAutocomplete
            contentType:(int32_t)contentType {
  [self applyConfigWithAutocomplete:enableAutocomplete contentType:contentType];
  _currentViewController = [_delegate viewControllerForIdentifier:viewId];
  _originalViewController = _currentViewController;
  while (!_currentViewController.view.window.canBecomeKeyWindow) {
    NSWindow* parentWindow = _currentViewController.view.window.parentWindow;
    if (![parentWindow.contentViewController isKindOfClass:[FlutterViewController class]]) {
      break;
    }
    _currentViewController = (FlutterViewController*)parentWindow.contentViewController;
  }
}

- (void)detach {
  [self resignAndRemoveFromSuperview];
  [_textInputContext discardMarkedText];
  _currentViewController = nil;
  _originalViewController = nil;
}

- (void)show {
  if (_currentViewController == nil) {
    return;
  }
  if (_client == nil) {
    [_currentViewController.view addSubview:self];
  }
  [self.window makeFirstResponder:self];
  _shown = YES;
}

- (void)hide {
  [self resignAndRemoveFromSuperview];
  _shown = NO;
}

- (void)discardMarkedText {
  [_textInputContext discardMarkedText];
}

#pragma mark - NSResponder

- (void)keyDown:(NSEvent*)event {
  [_currentViewController keyDown:event];
}

- (void)keyUp:(NSEvent*)event {
  [_currentViewController keyUp:event];
}

- (BOOL)performKeyEquivalent:(NSEvent*)event {
  if ([_currentViewController isDispatchingKeyEvent:event]) {
    return NO;
  }
  [event markAsKeyEquivalent];
  [_currentViewController keyDown:event];
  return YES;
}

- (void)flagsChanged:(NSEvent*)event {
  [_currentViewController flagsChanged:event];
}

- (void)mouseDown:(NSEvent*)event {
  [_currentViewController mouseDown:event];
}

- (void)mouseUp:(NSEvent*)event {
  [_currentViewController mouseUp:event];
}

- (void)mouseDragged:(NSEvent*)event {
  [_currentViewController mouseDragged:event];
}

- (void)rightMouseDown:(NSEvent*)event {
  [_currentViewController rightMouseDown:event];
}

- (void)rightMouseUp:(NSEvent*)event {
  [_currentViewController rightMouseUp:event];
}

- (void)rightMouseDragged:(NSEvent*)event {
  [_currentViewController rightMouseDragged:event];
}

- (void)otherMouseDown:(NSEvent*)event {
  [_currentViewController otherMouseDown:event];
}

- (void)otherMouseUp:(NSEvent*)event {
  [_currentViewController otherMouseUp:event];
}

- (void)otherMouseDragged:(NSEvent*)event {
  [_currentViewController otherMouseDragged:event];
}

- (void)mouseMoved:(NSEvent*)event {
  [_currentViewController mouseMoved:event];
}

- (void)scrollWheel:(NSEvent*)event {
  [_currentViewController scrollWheel:event];
}

- (NSTextInputContext*)inputContext {
  return _textInputContext;
}

static std::vector<uint16_t> CopyNSStringToUTF16(NSString* string) {
  if (string == nil || string.length == 0) {
    return {};
  }
  std::vector<uint16_t> units(string.length);
  [string getCharacters:reinterpret_cast<unichar*>(units.data())
                  range:NSMakeRange(0, string.length)];
  return units;
}

#pragma mark - NSTextInputClient

- (void)insertTab:(id)sender {
  // Implementing insertTab: makes AppKit send tab as a command instead of '\t'.
}

- (void)insertText:(id)string replacementRange:(NSRange)range {
  if (_callbacks.insert_text == nullptr) {
    return;
  }
  _eventProducedOutput = YES;
  NSString* rawString =
      [string isKindOfClass:[NSAttributedString class]] ? [string string] : string;
  std::vector<uint16_t> utf16 = CopyNSStringToUTF16(rawString);
  _callbacks.insert_text(utf16.empty() ? nullptr : utf16.data(), static_cast<int64_t>(utf16.size()),
                         range.location == NSNotFound ? -1 : static_cast<int64_t>(range.location),
                         range.location == NSNotFound ? 0 : static_cast<int64_t>(range.length));
}

- (void)doCommandBySelector:(SEL)selector {
  _eventProducedOutput |= selector != NSSelectorFromString(@"noop:");
  if (_callbacks.perform_selector != nullptr) {
    std::vector<uint16_t> utf16 = CopyNSStringToUTF16(NSStringFromSelector(selector));
    _callbacks.perform_selector(utf16.empty() ? nullptr : utf16.data(),
                                static_cast<int64_t>(utf16.size()));
  }
}

- (void)setMarkedText:(id)string
        selectedRange:(NSRange)selectedRange
     replacementRange:(NSRange)replacementRange {
  if (_callbacks.set_marked_text == nullptr) {
    return;
  }
  _eventProducedOutput = YES;
  NSString* rawString =
      [string isKindOfClass:[NSAttributedString class]] ? [string string] : string;
  std::vector<uint16_t> utf16 = CopyNSStringToUTF16(rawString);
  _callbacks.set_marked_text(
      utf16.empty() ? nullptr : utf16.data(), static_cast<int64_t>(utf16.size()),
      selectedRange.location == NSNotFound ? -1 : static_cast<int64_t>(selectedRange.location),
      selectedRange.location == NSNotFound ? 0 : static_cast<int64_t>(selectedRange.length),
      replacementRange.location == NSNotFound ? -1
                                              : static_cast<int64_t>(replacementRange.location),
      replacementRange.location == NSNotFound ? 0 : static_cast<int64_t>(replacementRange.length));
}

- (void)unmarkText {
  if (_callbacks.unmark_text != nullptr) {
    _callbacks.unmark_text();
  }
}

- (NSRange)selectedRange {
  if (_callbacks.get_selected_range == nullptr) {
    return NSMakeRange(NSNotFound, 0);
  }
  FlutterTextInputRange range = {-1, 0};
  _callbacks.get_selected_range(&range);
  return range.location < 0
             ? NSMakeRange(NSNotFound, 0)
             : NSMakeRange(static_cast<NSUInteger>(range.location),
                           static_cast<NSUInteger>(std::max<int64_t>(0, range.length)));
}

- (NSRange)markedRange {
  if (_callbacks.get_marked_range == nullptr) {
    return NSMakeRange(NSNotFound, 0);
  }
  FlutterTextInputRange range = {-1, 0};
  _callbacks.get_marked_range(&range);
  return range.location < 0
             ? NSMakeRange(NSNotFound, 0)
             : NSMakeRange(static_cast<NSUInteger>(range.location),
                           static_cast<NSUInteger>(std::max<int64_t>(0, range.length)));
}

- (BOOL)hasMarkedText {
  NSRange range = self.markedRange;
  return range.location != NSNotFound && range.length > 0;
}

- (NSAttributedString*)attributedSubstringForProposedRange:(NSRange)range
                                               actualRange:(NSRangePointer)actualRange {
  if (_callbacks.get_substring == nullptr || range.location == NSNotFound) {
    return nil;
  }
  FlutterTextInputRange actual = {-1, 0};
  uint16_t* utf16 = _callbacks.get_substring(static_cast<int64_t>(range.location),
                                             static_cast<int64_t>(range.length), &actual);
  if (actual.location < 0) {
    free(utf16);
    return nil;
  }
  NSUInteger length = static_cast<NSUInteger>(std::max<int64_t>(0, actual.length));
  NSString* substring =
      utf16 != nullptr
          ? [[NSString alloc] initWithCharacters:reinterpret_cast<const unichar*>(utf16)
                                          length:length]
          : @"";
  free(utf16);
  if (substring == nil) {
    return nil;
  }
  if (actualRange != nil) {
    *actualRange = NSMakeRange(static_cast<NSUInteger>(actual.location), length);
  }
  return [[NSAttributedString alloc] initWithString:substring attributes:nil];
}

- (NSArray<NSString*>*)validAttributesForMarkedText {
  return @[];
}

- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actualRange {
  if (!_originalViewController.viewLoaded || _callbacks.get_first_rect == nullptr) {
    return CGRectZero;
  }
  FlutterTextInputRect viewRect = {};
  int64_t location = range.location == NSNotFound ? -1 : static_cast<int64_t>(range.location);
  int64_t length = range.location == NSNotFound ? 0 : static_cast<int64_t>(range.length);
  if (!_callbacks.get_first_rect(location, length, &viewRect)) {
    return CGRectZero;
  }
  const NSView* fromView = _originalViewController.flutterView;
  const CGRect rectInWindow =
      [fromView convertRect:CGRectMake(viewRect.x, viewRect.y, viewRect.width, viewRect.height)
                     toView:nil];
  NSWindow* window = fromView.window;
  return window ? [window convertRectToScreen:rectInWindow] : rectInWindow;
}

- (NSUInteger)characterIndexForPoint:(NSPoint)point {
  return 0;
}

@end

// NOLINTBEGIN(google-objc-function-naming)

void InternalFlutter_TextInput_Initialize(int64_t engine_id,
                                          const FlutterTextInputCallbacks* callbacks) {
  FlutterEngine* engine = [FlutterEngine engineForIdentifier:engine_id];
  if (engine == nil || callbacks == nullptr) {
    return;
  }
  [engine.textInputPlugin initializeWithCallbacks:*callbacks];
}

void InternalFlutter_TextInput_Dispose(int64_t engine_id) {
  [[FlutterEngine engineForIdentifier:engine_id].textInputPlugin dispose];
}

void InternalFlutter_TextInput_Attach(int64_t engine_id,
                                      int64_t view_id,
                                      bool enable_autocomplete,
                                      int32_t content_type) {
  [[FlutterEngine engineForIdentifier:engine_id].textInputPlugin attachForViewId:view_id
                                                              enableAutocomplete:enable_autocomplete
                                                                     contentType:content_type];
}

void InternalFlutter_TextInput_Detach(int64_t engine_id) {
  [[FlutterEngine engineForIdentifier:engine_id].textInputPlugin detach];
}

void InternalFlutter_TextInput_Show(int64_t engine_id) {
  [[FlutterEngine engineForIdentifier:engine_id].textInputPlugin show];
}

void InternalFlutter_TextInput_Hide(int64_t engine_id) {
  [[FlutterEngine engineForIdentifier:engine_id].textInputPlugin hide];
}

void InternalFlutter_TextInput_UpdateConfig(int64_t engine_id,
                                            bool enable_autocomplete,
                                            int32_t content_type) {
  [[FlutterEngine engineForIdentifier:engine_id].textInputPlugin
      applyConfigWithAutocomplete:enable_autocomplete
                      contentType:content_type];
}

void InternalFlutter_TextInput_DiscardMarkedText(int64_t engine_id) {
  [[FlutterEngine engineForIdentifier:engine_id].textInputPlugin discardMarkedText];
}

// NOLINTEND(google-objc-function-naming)
