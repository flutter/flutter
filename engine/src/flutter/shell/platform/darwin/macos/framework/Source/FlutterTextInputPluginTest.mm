// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterTextInputPlugin.h"

#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "flutter/common/constants.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterDartProject_Internal.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterEngine_Internal.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterViewController_Internal.h"
#include "flutter/testing/testing.h"
#include "gtest/gtest.h"

FLUTTER_ASSERT_ARC

namespace flutter::testing {

namespace {

struct FakeDartTextInputState {
  std::u16string text;
  FlutterTextInputRange selected = {-1, 0};
  FlutterTextInputRange marked = {-1, 0};
  bool has_first_rect = false;
  FlutterTextInputRect first_rect = {};

  std::vector<std::u16string> inserted_texts;
  std::vector<FlutterTextInputRange> inserted_replacement_ranges;
  std::vector<std::u16string> marked_texts;
  std::vector<std::u16string> selectors;
  int unmark_count = 0;
};

FakeDartTextInputState* g_state = nullptr;

uint16_t* FakeGetSubstring(int64_t location,
                           int64_t length,
                           FlutterTextInputRange* out_actual_range) {
  if (location < 0 || static_cast<size_t>(location) >= g_state->text.size()) {
    out_actual_range->location = -1;
    out_actual_range->length = 0;
    return nullptr;
  }
  size_t clamped = std::min<size_t>(static_cast<size_t>(length), g_state->text.size() - location);
  out_actual_range->location = location;
  out_actual_range->length = static_cast<int64_t>(clamped);
  uint16_t* buf = static_cast<uint16_t*>(calloc(clamped, sizeof(uint16_t)));
  memcpy(buf, g_state->text.data() + location, clamped * sizeof(uint16_t));
  return buf;
}

void FakeGetSelectedRange(FlutterTextInputRange* out_range) {
  *out_range = g_state->selected;
}

void FakeGetMarkedRange(FlutterTextInputRange* out_range) {
  *out_range = g_state->marked;
}

bool FakeGetFirstRect(int64_t location, int64_t length, FlutterTextInputRect* out_rect) {
  if (!g_state->has_first_rect) {
    return false;
  }
  *out_rect = g_state->first_rect;
  return true;
}

void FakeInsertText(const uint16_t* text,
                    int64_t text_length,
                    int64_t replacement_location,
                    int64_t replacement_length) {
  g_state->inserted_texts.emplace_back(
      text ? reinterpret_cast<const char16_t*>(text) : u"",
      text && text_length > 0 ? static_cast<size_t>(text_length) : 0);
  g_state->inserted_replacement_ranges.push_back({replacement_location, replacement_length});
}

void FakeSetMarkedText(const uint16_t* text,
                       int64_t text_length,
                       int64_t selected_location,
                       int64_t selected_length,
                       int64_t replacement_location,
                       int64_t replacement_length) {
  g_state->marked_texts.emplace_back(
      text ? reinterpret_cast<const char16_t*>(text) : u"",
      text && text_length > 0 ? static_cast<size_t>(text_length) : 0);
}

void FakeUnmarkText(void) {
  g_state->unmark_count++;
}

void FakePerformSelector(const uint16_t* selector_name, int64_t length) {
  g_state->selectors.emplace_back(
      selector_name ? reinterpret_cast<const char16_t*>(selector_name) : u"",
      selector_name && length > 0 ? static_cast<size_t>(length) : 0);
}

FlutterTextInputCallbacks MakeCallbacks() {
  return FlutterTextInputCallbacks{
      .get_substring = FakeGetSubstring,
      .get_selected_range = FakeGetSelectedRange,
      .get_marked_range = FakeGetMarkedRange,
      .get_first_rect = FakeGetFirstRect,
      .insert_text = FakeInsertText,
      .set_marked_text = FakeSetMarkedText,
      .unmark_text = FakeUnmarkText,
      .perform_selector = FakePerformSelector,
  };
}

FlutterViewController* CreateTestViewController(NSWindow** out_window) {
  NSString* fixtures = @(testing::GetFixturesPath());
  FlutterDartProject* project = [[FlutterDartProject alloc]
      initWithAssetsPath:fixtures
             ICUDataPath:[fixtures stringByAppendingString:@"/icudtl.dat"]];
  FlutterViewController* viewController = [[FlutterViewController alloc] initWithProject:project];
  [viewController loadView];
  NSWindow* window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 800, 600)
                                                 styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered
                                                     defer:NO];
  window.contentView = viewController.view;
  if (out_window != nullptr) {
    *out_window = window;
  }
  return viewController;
}

}  // namespace

TEST(FlutterTextInputPluginTest, QueriesDartStateSynchronously) {
  NSWindow* window = nil;
  FlutterViewController* viewController = CreateTestViewController(&window);
  int64_t engineId = viewController.engine.engineIdentifier;

  FakeDartTextInputState state;
  state.text = u"hello world";
  state.selected = {2, 3};
  state.marked = {6, 5};

  g_state = &state;
  FlutterTextInputCallbacks callbacks = MakeCallbacks();
  InternalFlutter_TextInput_Initialize(engineId, &callbacks);
  InternalFlutter_TextInput_Attach(engineId, flutter::kFlutterImplicitViewId, true,
                                   kFlutterTextInputContentTypeNone);

  FlutterTextInputPlugin* plugin = viewController.engine.textInputPlugin;
  EXPECT_TRUE(NSEqualRanges(plugin.selectedRange, NSMakeRange(2, 3)));
  EXPECT_TRUE(NSEqualRanges(plugin.markedRange, NSMakeRange(6, 5)));
  EXPECT_TRUE(plugin.hasMarkedText);

  NSRange actualRange = NSMakeRange(NSNotFound, 0);
  NSAttributedString* sub = [plugin attributedSubstringForProposedRange:NSMakeRange(6, 100)
                                                            actualRange:&actualRange];
  EXPECT_TRUE([sub.string isEqualToString:@"world"]);
  EXPECT_TRUE(NSEqualRanges(actualRange, NSMakeRange(6, 5)));

  InternalFlutter_TextInput_Dispose(engineId);
}

TEST(FlutterTextInputPluginTest, ForwardsEditsAndSelectorsToDart) {
  NSWindow* window = nil;
  FlutterViewController* viewController = CreateTestViewController(&window);
  int64_t engineId = viewController.engine.engineIdentifier;

  FakeDartTextInputState state;
  g_state = &state;
  FlutterTextInputCallbacks callbacks = MakeCallbacks();
  InternalFlutter_TextInput_Initialize(engineId, &callbacks);
  InternalFlutter_TextInput_Attach(engineId, flutter::kFlutterImplicitViewId, false,
                                   kFlutterTextInputContentTypePassword);

  FlutterTextInputPlugin* plugin = viewController.engine.textInputPlugin;
  EXPECT_FALSE(plugin.automaticTextCompletionEnabled);
  if (@available(macOS 11.0, *)) {
    EXPECT_TRUE([plugin.contentType isEqualToString:NSTextContentTypePassword]);
  }

  [plugin insertText:@"abc" replacementRange:NSMakeRange(1, 2)];
  ASSERT_EQ(state.inserted_texts.size(), 1u);
  EXPECT_EQ(state.inserted_texts[0], u"abc");
  EXPECT_EQ(state.inserted_replacement_ranges[0].location, 1);
  EXPECT_EQ(state.inserted_replacement_ranges[0].length, 2);

  [plugin setMarkedText:@"nihon"
          selectedRange:NSMakeRange(5, 0)
       replacementRange:NSMakeRange(NSNotFound, 0)];
  ASSERT_EQ(state.marked_texts.size(), 1u);
  EXPECT_EQ(state.marked_texts[0], u"nihon");

  [plugin unmarkText];
  EXPECT_EQ(state.unmark_count, 1);

  [plugin doCommandBySelector:@selector(insertNewline:)];
  [plugin doCommandBySelector:@selector(moveLeft:)];
  ASSERT_EQ(state.selectors.size(), 2u);
  EXPECT_EQ(state.selectors[0], u"insertNewline:");
  EXPECT_EQ(state.selectors[1], u"moveLeft:");

  InternalFlutter_TextInput_Dispose(engineId);
}

TEST(FlutterTextInputPluginTest, ShowAndHideManageViewHierarchyAndFirstResponder) {
  NSWindow* window = nil;
  FlutterViewController* viewController = CreateTestViewController(&window);
  int64_t engineId = viewController.engine.engineIdentifier;

  FlutterTextInputPlugin* plugin = viewController.engine.textInputPlugin;
  EXPECT_EQ(plugin.superview, nil);
  EXPECT_FALSE(plugin.isFirstResponder);

  InternalFlutter_TextInput_Attach(engineId, flutter::kFlutterImplicitViewId, false,
                                   kFlutterTextInputContentTypeNone);
  InternalFlutter_TextInput_Show(engineId);
  EXPECT_EQ(plugin.superview, viewController.view);
  EXPECT_TRUE(plugin.isFirstResponder);

  InternalFlutter_TextInput_Hide(engineId);
  EXPECT_EQ(plugin.superview, nil);
  EXPECT_FALSE(plugin.isFirstResponder);

  InternalFlutter_TextInput_Detach(engineId);
  EXPECT_EQ(plugin.currentViewController, nil);
}

TEST(FlutterTextInputPluginTest, FirstRectForCharacterRangePullsFromDart) {
  NSWindow* window = nil;
  FlutterViewController* viewController = CreateTestViewController(&window);
  int64_t engineId = viewController.engine.engineIdentifier;

  FakeDartTextInputState state;
  state.has_first_rect = true;
  state.first_rect = {10, 20, 2, 18};

  g_state = &state;
  FlutterTextInputCallbacks callbacks = MakeCallbacks();
  InternalFlutter_TextInput_Initialize(engineId, &callbacks);
  InternalFlutter_TextInput_Attach(engineId, flutter::kFlutterImplicitViewId, false,
                                   kFlutterTextInputContentTypeNone);

  FlutterTextInputPlugin* plugin = viewController.engine.textInputPlugin;
  NSRect rect = [plugin firstRectForCharacterRange:NSMakeRange(0, 0) actualRange:nil];
  EXPECT_EQ(rect.size.width, 2);
  EXPECT_EQ(rect.size.height, 18);

  InternalFlutter_TextInput_Dispose(engineId);
}

}  // namespace flutter::testing
