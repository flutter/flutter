// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import <XCTest/XCTest.h>

#include <algorithm>
#include <cmath>
#include <memory>
#include <span>

#include "flutter/common/constants.h"
#include "flutter/lib/ui/semantics/custom_accessibility_action.h"
#include "flutter/lib/ui/semantics/semantics_node.h"
#include "flutter/lib/ui/semantics/string_attribute.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/SemanticsNodeTestBuilder.h"
#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/embedder/embedder_semantics_update.h"

FLUTTER_ASSERT_ARC

using flutter::testing::SemanticsNodeBuilder;

namespace {

// Returns the node with `id` in `update`, or nullptr if `update` has no such node.
const FlutterSemanticsNode2* FindNode(const FlutterSemanticsUpdate2* update, int32_t id) {
  std::span nodes(update->nodes, update->node_count);
  auto it = std::ranges::find_if(nodes, [id](auto* node) { return node->id == id; });
  return it == nodes.end() ? nullptr : *it;
}

// Returns the custom action with `id` in `update`, or nullptr if `update` has no such action.
const FlutterSemanticsCustomAction2* FindCustomAction(const FlutterSemanticsUpdate2* update,
                                                      int32_t id) {
  std::span actions(update->custom_actions, update->custom_action_count);
  auto it = std::ranges::find_if(actions, [id](auto* action) { return action->id == id; });
  return it == actions.end() ? nullptr : *it;
}

}  // namespace

// Tests `flutter::EmbedderSemanticsUpdate2`, which converts the engine's semantics updates to the
// embedder API's `FlutterSemanticsUpdate2`, for the fields that the iOS semantics objects read.
@interface SemanticsUpdateConversionTest : XCTestCase
@end

@implementation SemanticsUpdateConversionTest

- (void)testConvertsNodeFields {
  flutter::SemanticsNode node =
      SemanticsNodeBuilder(7)
          .Label("label")
          .Flags({
              .isChecked = flutter::SemanticsCheckState::kMixed,
              .isSelected = flutter::SemanticsTristate::kTrue,
              .isEnabled = flutter::SemanticsTristate::kFalse,
              .isButton = true,
              .isHidden = true,
              .isLiveRegion = true,
          })
          .Actions({flutter::SemanticsAction::kTap, flutter::SemanticsAction::kCustomAction})
          .Rect(1, 2, 30, 40)
          .Transform(SkM44::Translate(5, 6))
          .ScrollPosition(12.5)
          .ScrollExtentMax(100.0)
          .Children({8, 9})
          .CustomActions({3})
          .Build();
  node.childrenInHitTestOrder = {9, 8};
  node.hint = "hint";
  node.value = "value";
  node.increasedValue = "more";
  node.decreasedValue = "less";
  node.tooltip = "tooltip";
  node.identifier = "identifier";
  node.headingLevel = 2;
  node.textDirection = 1;
  node.platformViewId = 42;
  // The update points to the strings and arrays of `nodes` and `actions`, so both must outlive it.
  flutter::SemanticsNodeUpdates nodes = {{node.id, node}};
  flutter::CustomAccessibilityActionUpdates actions;
  flutter::EmbedderSemanticsUpdate2 update(flutter::kFlutterImplicitViewId, nodes, actions);

  XCTAssertEqual(update.get()->view_id, flutter::kFlutterImplicitViewId);
  XCTAssertEqual(update.get()->node_count, 1u);
  const FlutterSemanticsNode2* converted = FindNode(update.get(), 7);
  XCTAssertTrue(converted != nullptr);
  if (!converted) {
    return;
  }

  XCTAssertEqual(converted->struct_size, sizeof(FlutterSemanticsNode2));
  XCTAssertEqualObjects(@(converted->label), @"label");
  XCTAssertEqualObjects(@(converted->hint), @"hint");
  XCTAssertEqualObjects(@(converted->value), @"value");
  XCTAssertEqualObjects(@(converted->increased_value), @"more");
  XCTAssertEqualObjects(@(converted->decreased_value), @"less");
  XCTAssertEqualObjects(@(converted->tooltip), @"tooltip");
  XCTAssertEqualObjects(@(converted->identifier), @"identifier");
  XCTAssertEqual(converted->heading_level, 2);
  XCTAssertEqual(converted->text_direction, kFlutterTextDirectionRTL);
  XCTAssertEqual(converted->platform_view_id, 42);
  XCTAssertEqual(static_cast<int32_t>(converted->actions),
                 kFlutterSemanticsActionTap | kFlutterSemanticsActionCustomAction);

  XCTAssertTrue(converted->flags2 != nullptr);
  if (converted->flags2) {
    XCTAssertEqual(converted->flags2->is_checked, kFlutterCheckStateMixed);
    XCTAssertEqual(converted->flags2->is_selected, kFlutterTristateTrue);
    XCTAssertEqual(converted->flags2->is_enabled, kFlutterTristateFalse);
    XCTAssertEqual(converted->flags2->is_toggled, kFlutterTristateNone);
    XCTAssertTrue(converted->flags2->is_button);
    XCTAssertTrue(converted->flags2->is_hidden);
    XCTAssertTrue(converted->flags2->is_live_region);
    XCTAssertFalse(converted->flags2->is_text_field);
    XCTAssertFalse(converted->flags2->has_implicit_scrolling);
  }

  XCTAssertEqual(converted->rect.left, 1);
  XCTAssertEqual(converted->rect.top, 2);
  XCTAssertEqual(converted->rect.right, 31);
  XCTAssertEqual(converted->rect.bottom, 42);
  XCTAssertEqual(converted->transform.scaleX, 1);
  XCTAssertEqual(converted->transform.skewX, 0);
  XCTAssertEqual(converted->transform.transX, 5);
  XCTAssertEqual(converted->transform.skewY, 0);
  XCTAssertEqual(converted->transform.scaleY, 1);
  XCTAssertEqual(converted->transform.transY, 6);
  XCTAssertEqual(converted->transform.pers0, 0);
  XCTAssertEqual(converted->transform.pers1, 0);
  XCTAssertEqual(converted->transform.pers2, 1);
  XCTAssertEqual(converted->scroll_position, 12.5);
  XCTAssertEqual(converted->scroll_extent_max, 100.0);

  XCTAssertEqual(converted->child_count, 2u);
  XCTAssertEqual(converted->children_in_traversal_order[0], 8);
  XCTAssertEqual(converted->children_in_traversal_order[1], 9);
  XCTAssertEqual(converted->children_in_hit_test_order[0], 9);
  XCTAssertEqual(converted->children_in_hit_test_order[1], 8);
  XCTAssertEqual(converted->custom_accessibility_actions_count, 1u);
  XCTAssertEqual(converted->custom_accessibility_actions[0], 3);
}

- (void)testScrollFieldsOfNodesThatDoNotScrollAreNaN {
  flutter::SemanticsNodeUpdates nodes = {{1, SemanticsNodeBuilder(1).Label("label").Build()}};
  flutter::CustomAccessibilityActionUpdates actions;
  flutter::EmbedderSemanticsUpdate2 update(flutter::kFlutterImplicitViewId, nodes, actions);

  const FlutterSemanticsNode2* converted = FindNode(update.get(), 1);
  XCTAssertTrue(converted != nullptr);
  if (!converted) {
    return;
  }
  XCTAssertTrue(std::isnan(converted->scroll_position));
  XCTAssertTrue(std::isnan(converted->scroll_extent_max));
  XCTAssertEqual(converted->child_count, 0u);
  XCTAssertEqual(converted->custom_accessibility_actions_count, 0u);
  XCTAssertEqual(converted->platform_view_id, -1);
}

- (void)testConvertsCustomActions {
  flutter::CustomAccessibilityAction archive;
  archive.id = 3;
  archive.label = "Archive";
  flutter::CustomAccessibilityAction open;
  open.id = 4;
  open.label = "Open";
  open.overrideId = static_cast<int32_t>(flutter::SemanticsAction::kTap);
  flutter::SemanticsNodeUpdates nodes;
  flutter::CustomAccessibilityActionUpdates actions = {{archive.id, archive}, {open.id, open}};
  flutter::EmbedderSemanticsUpdate2 update(flutter::kFlutterImplicitViewId, nodes, actions);

  XCTAssertEqual(update.get()->node_count, 0u);
  XCTAssertEqual(update.get()->custom_action_count, 2u);
  const FlutterSemanticsCustomAction2* convertedArchive = FindCustomAction(update.get(), 3);
  const FlutterSemanticsCustomAction2* convertedOpen = FindCustomAction(update.get(), 4);
  XCTAssertTrue(convertedArchive != nullptr);
  XCTAssertTrue(convertedOpen != nullptr);
  if (!convertedArchive || !convertedOpen) {
    return;
  }
  XCTAssertEqualObjects(@(convertedArchive->label), @"Archive");
  // An action that does not override a standard action has an override action of -1.
  XCTAssertEqual(static_cast<int32_t>(convertedArchive->override_action), -1);
  XCTAssertEqualObjects(@(convertedOpen->label), @"Open");
  XCTAssertEqual(convertedOpen->override_action, kFlutterSemanticsActionTap);
}

- (void)testConvertsStringAttributes {
  flutter::SemanticsNode node = SemanticsNodeBuilder(1).Label("label").Build();
  auto locale = std::make_shared<flutter::LocaleStringAttribute>();
  locale->start = 0;
  locale->end = 2;
  locale->type = flutter::StringAttributeType::kLocale;
  locale->locale = "en-MX";
  auto spellOut = std::make_shared<flutter::SpellOutStringAttribute>();
  spellOut->start = 2;
  spellOut->end = 3;
  spellOut->type = flutter::StringAttributeType::kSpellOut;
  node.labelAttributes = {locale, spellOut};
  flutter::SemanticsNodeUpdates nodes = {{node.id, node}};
  flutter::CustomAccessibilityActionUpdates actions;
  flutter::EmbedderSemanticsUpdate2 update(flutter::kFlutterImplicitViewId, nodes, actions);

  const FlutterSemanticsNode2* converted = FindNode(update.get(), 1);
  XCTAssertTrue(converted != nullptr);
  if (!converted) {
    return;
  }
  XCTAssertEqual(converted->hint_attribute_count, 0u);
  XCTAssertEqual(converted->value_attribute_count, 0u);
  XCTAssertEqual(converted->label_attribute_count, 2u);
  if (converted->label_attribute_count != 2) {
    return;
  }
  const FlutterStringAttribute* convertedLocale = converted->label_attributes[0];
  XCTAssertEqual(convertedLocale->type, FlutterStringAttributeType::kLocale);
  XCTAssertEqual(convertedLocale->start, 0u);
  XCTAssertEqual(convertedLocale->end, 2u);
  XCTAssertTrue(convertedLocale->locale != nullptr);
  if (convertedLocale->locale) {
    XCTAssertEqualObjects(@(convertedLocale->locale->locale), @"en-MX");
  }
  const FlutterStringAttribute* convertedSpellOut = converted->label_attributes[1];
  XCTAssertEqual(convertedSpellOut->type, FlutterStringAttributeType::kSpellOut);
  XCTAssertEqual(convertedSpellOut->start, 2u);
  XCTAssertEqual(convertedSpellOut->end, 3u);
}

@end
