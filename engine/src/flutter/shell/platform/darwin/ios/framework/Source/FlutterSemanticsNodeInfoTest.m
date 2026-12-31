// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterSemanticsNodeInfo.h"

#import <QuartzCore/QuartzCore.h>
#import <XCTest/XCTest.h>

#include <math.h>

#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"

FLUTTER_ASSERT_ARC

@interface FlutterSemanticsNodeInfoTest : XCTestCase
@end

@implementation FlutterSemanticsNodeInfoTest

// Returns a node info with a value set for every property.
- (FlutterMutableSemanticsNodeInfo*)nodeInfoWithEveryPropertySet {
  FlutterMutableSemanticsNodeInfo* info = [[FlutterMutableSemanticsNodeInfo alloc] init];
  info.uid = 7;
  FlutterSemanticsFlags flags = info.flags;
  flags.is_button = true;
  flags.is_checked = kFlutterCheckStateMixed;
  info.flags = flags;
  info.actions =
      (FlutterSemanticsAction)(kFlutterSemanticsActionTap | kFlutterSemanticsActionIncrease);
  info.rect = CGRectMake(1, 2, 3, 4);
  info.transform = CATransform3DMakeTranslation(5, 6, 7);
  info.label = @"label";
  info.labelAttributes =
      @[ [FlutterSemanticsStringAttributeInfo spellOutAttributeWithRange:NSMakeRange(0, 5)] ];
  info.hint = @"hint";
  info.hintAttributes =
      @[ [FlutterSemanticsStringAttributeInfo localeAttributeWithRange:NSMakeRange(0, 4)
                                                                locale:@"en-AU"] ];
  info.value = @"value";
  info.valueAttributes =
      @[ [FlutterSemanticsStringAttributeInfo spellOutAttributeWithRange:NSMakeRange(1, 2)] ];
  info.increasedValue = @"more";
  info.decreasedValue = @"less";
  info.tooltip = @"tooltip";
  info.identifier = @"identifier";
  info.locale = @"fr-FR";
  info.scrollPosition = 10;
  info.scrollExtentMax = 100;
  info.childrenInTraversalOrder = @[ @1, @2 ];
  info.childrenInHitTestOrder = @[ @2, @1 ];
  info.customAccessibilityActions = @[ @11 ];
  info.platformViewId = 42;
  info.headingLevel = 3;
  return info;
}

// Asserts that `info` has the values that `nodeInfoWithEveryPropertySet` sets.
- (void)assertEveryPropertyIsSet:(FlutterSemanticsNodeInfo*)info {
  XCTAssertEqual(info.uid, 7);
  XCTAssertEqual(info.flags.struct_size, sizeof(FlutterSemanticsFlags));
  XCTAssertTrue(info.flags.is_button);
  XCTAssertEqual(info.flags.is_checked, kFlutterCheckStateMixed);
  XCTAssertEqual((int32_t)info.actions,
                 kFlutterSemanticsActionTap | kFlutterSemanticsActionIncrease);
  XCTAssertTrue(CGRectEqualToRect(info.rect, CGRectMake(1, 2, 3, 4)));
  XCTAssertTrue(
      CATransform3DEqualToTransform(info.transform, CATransform3DMakeTranslation(5, 6, 7)));
  XCTAssertEqualObjects(info.label, @"label");
  XCTAssertEqual(info.labelAttributes.count, 1u);
  XCTAssertEqual(info.labelAttributes[0].type, kSpellOut);
  XCTAssertTrue(NSEqualRanges(info.labelAttributes[0].range, NSMakeRange(0, 5)));
  XCTAssertEqualObjects(info.hint, @"hint");
  XCTAssertEqual(info.hintAttributes.count, 1u);
  XCTAssertEqual(info.hintAttributes[0].type, kLocale);
  XCTAssertTrue(NSEqualRanges(info.hintAttributes[0].range, NSMakeRange(0, 4)));
  XCTAssertEqualObjects(info.hintAttributes[0].locale, @"en-AU");
  XCTAssertEqualObjects(info.value, @"value");
  XCTAssertEqual(info.valueAttributes.count, 1u);
  XCTAssertTrue(NSEqualRanges(info.valueAttributes[0].range, NSMakeRange(1, 2)));
  XCTAssertEqualObjects(info.increasedValue, @"more");
  XCTAssertEqualObjects(info.decreasedValue, @"less");
  XCTAssertEqualObjects(info.tooltip, @"tooltip");
  XCTAssertEqualObjects(info.identifier, @"identifier");
  XCTAssertEqualObjects(info.locale, @"fr-FR");
  XCTAssertEqual(info.scrollPosition, 10.0);
  XCTAssertEqual(info.scrollExtentMax, 100.0);
  XCTAssertEqualObjects(info.childrenInTraversalOrder, (@[ @1, @2 ]));
  XCTAssertEqualObjects(info.childrenInHitTestOrder, (@[ @2, @1 ]));
  XCTAssertEqualObjects(info.customAccessibilityActions, (@[ @11 ]));
  XCTAssertEqual(info.platformViewId, 42);
  XCTAssertEqual(info.headingLevel, 3);
}

- (void)testNewNodeInfoHasDefaults {
  FlutterMutableSemanticsNodeInfo* info = [[FlutterMutableSemanticsNodeInfo alloc] init];

  XCTAssertEqual(info.uid, 0);
  XCTAssertEqual(info.flags.struct_size, sizeof(FlutterSemanticsFlags));
  XCTAssertEqual(info.flags.is_checked, kFlutterCheckStateNone);
  XCTAssertEqual(info.flags.is_selected, kFlutterTristateNone);
  XCTAssertFalse(info.flags.is_button);
  XCTAssertEqual((int32_t)info.actions, 0);
  XCTAssertTrue(CGRectEqualToRect(info.rect, CGRectZero));
  XCTAssertTrue(CATransform3DIsIdentity(info.transform));
  XCTAssertEqualObjects(info.label, @"");
  XCTAssertEqualObjects(info.labelAttributes, @[]);
  XCTAssertEqualObjects(info.hint, @"");
  XCTAssertEqualObjects(info.hintAttributes, @[]);
  XCTAssertEqualObjects(info.value, @"");
  XCTAssertEqualObjects(info.valueAttributes, @[]);
  XCTAssertEqualObjects(info.increasedValue, @"");
  XCTAssertEqualObjects(info.decreasedValue, @"");
  XCTAssertEqualObjects(info.tooltip, @"");
  XCTAssertEqualObjects(info.identifier, @"");
  XCTAssertEqualObjects(info.locale, @"");
  XCTAssertTrue(isnan(info.scrollPosition));
  XCTAssertTrue(isnan(info.scrollExtentMax));
  XCTAssertEqualObjects(info.childrenInTraversalOrder, @[]);
  XCTAssertEqualObjects(info.childrenInHitTestOrder, @[]);
  XCTAssertEqualObjects(info.customAccessibilityActions, @[]);
  XCTAssertEqual(info.platformViewId, -1);
  XCTAssertFalse([info isPlatformViewNode]);
  XCTAssertEqual(info.headingLevel, 0);
}

- (void)testSetsEveryProperty {
  [self assertEveryPropertyIsSet:[self nodeInfoWithEveryPropertySet]];
}

- (void)testHasAction {
  FlutterMutableSemanticsNodeInfo* info = [[FlutterMutableSemanticsNodeInfo alloc] init];
  info.actions =
      (FlutterSemanticsAction)(kFlutterSemanticsActionTap | kFlutterSemanticsActionIncrease);

  XCTAssertTrue([info hasAction:kFlutterSemanticsActionTap]);
  XCTAssertTrue([info hasAction:kFlutterSemanticsActionIncrease]);
  XCTAssertFalse([info hasAction:kFlutterSemanticsActionDecrease]);
}

- (void)testIsPlatformViewNode {
  FlutterMutableSemanticsNodeInfo* info = [[FlutterMutableSemanticsNodeInfo alloc] init];
  XCTAssertFalse([info isPlatformViewNode]);

  info.platformViewId = 0;
  XCTAssertTrue([info isPlatformViewNode]);
}

- (void)testCopyOfMutableNodeInfoIsImmutableAndKeepsEveryProperty {
  FlutterMutableSemanticsNodeInfo* info = [self nodeInfoWithEveryPropertySet];

  FlutterSemanticsNodeInfo* copy = [info copy];

  XCTAssertNotEqual(copy, info);
  XCTAssertFalse([copy isKindOfClass:[FlutterMutableSemanticsNodeInfo class]]);
  [self assertEveryPropertyIsSet:copy];
}

- (void)testCopyDoesNotChangeWhenTheOriginalChanges {
  FlutterMutableSemanticsNodeInfo* info = [self nodeInfoWithEveryPropertySet];
  FlutterSemanticsNodeInfo* copy = [info copy];

  info.label = @"another label";
  info.uid = 8;
  info.childrenInTraversalOrder = @[];

  [self assertEveryPropertyIsSet:copy];
}

- (void)testCopyOfImmutableNodeInfoIsTheSameObject {
  FlutterSemanticsNodeInfo* info = [[self nodeInfoWithEveryPropertySet] copy];

  XCTAssertEqual([info copy], info);
}

- (void)testMutableCopyKeepsEveryPropertyAndCanChange {
  FlutterSemanticsNodeInfo* info = [[self nodeInfoWithEveryPropertySet] copy];

  FlutterMutableSemanticsNodeInfo* mutableCopy = [info mutableCopy];

  XCTAssertTrue([mutableCopy isKindOfClass:[FlutterMutableSemanticsNodeInfo class]]);
  [self assertEveryPropertyIsSet:mutableCopy];
  mutableCopy.value = @"another value";
  XCTAssertEqualObjects(mutableCopy.value, @"another value");
  // The original keeps its value.
  [self assertEveryPropertyIsSet:info];
}

- (void)testCopiesMutableStringsAndArrays {
  NSMutableString* label = [NSMutableString stringWithString:@"label"];
  NSMutableArray<NSNumber*>* children = [NSMutableArray arrayWithObject:@1];
  FlutterMutableSemanticsNodeInfo* info = [[FlutterMutableSemanticsNodeInfo alloc] init];
  info.label = label;
  info.childrenInTraversalOrder = children;

  [label appendString:@" changed"];
  [children addObject:@2];

  XCTAssertEqualObjects(info.label, @"label");
  XCTAssertEqualObjects(info.childrenInTraversalOrder, (@[ @1 ]));
}

@end
