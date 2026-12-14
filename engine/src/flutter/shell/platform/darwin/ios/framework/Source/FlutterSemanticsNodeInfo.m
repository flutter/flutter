// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterSemanticsNodeInfo.h"

#include <math.h>

#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"

FLUTTER_ASSERT_ARC

@implementation FlutterSemanticsStringAttributeInfo

- (instancetype)initWithType:(FlutterStringAttributeType)type
                       range:(NSRange)range
                      locale:(nullable NSString*)locale {
  if (self = [super init]) {
    _type = type;
    _range = range;
    _locale = [locale copy];
  }
  return self;
}

+ (instancetype)spellOutAttributeWithRange:(NSRange)range {
  return [[self alloc] initWithType:kSpellOut range:range locale:nil];
}

+ (instancetype)localeAttributeWithRange:(NSRange)range locale:(NSString*)locale {
  return [[self alloc] initWithType:kLocale range:range locale:locale];
}

@end

// The setters that `FlutterMutableSemanticsNodeInfo` makes public.
@interface FlutterSemanticsNodeInfo ()
@property(nonatomic, readwrite) int32_t uid;
@property(nonatomic, readwrite) FlutterSemanticsFlags flags;
@property(nonatomic, readwrite) FlutterSemanticsAction actions;
@property(nonatomic, readwrite) CGRect rect;
@property(nonatomic, readwrite) CATransform3D transform;
@property(nonatomic, readwrite, copy) NSString* label;
@property(nonatomic, readwrite, copy)
    NSArray<FlutterSemanticsStringAttributeInfo*>* labelAttributes;
@property(nonatomic, readwrite, copy) NSString* hint;
@property(nonatomic, readwrite, copy) NSArray<FlutterSemanticsStringAttributeInfo*>* hintAttributes;
@property(nonatomic, readwrite, copy) NSString* value;
@property(nonatomic, readwrite, copy)
    NSArray<FlutterSemanticsStringAttributeInfo*>* valueAttributes;
@property(nonatomic, readwrite, copy) NSString* increasedValue;
@property(nonatomic, readwrite, copy) NSString* decreasedValue;
@property(nonatomic, readwrite, copy) NSString* tooltip;
@property(nonatomic, readwrite, copy) NSString* identifier;
@property(nonatomic, readwrite, copy) NSString* locale;
@property(nonatomic, readwrite) double scrollPosition;
@property(nonatomic, readwrite) double scrollExtentMax;
@property(nonatomic, readwrite, copy) NSArray<NSNumber*>* childrenInTraversalOrder;
@property(nonatomic, readwrite, copy) NSArray<NSNumber*>* childrenInHitTestOrder;
@property(nonatomic, readwrite, copy) NSArray<NSNumber*>* customAccessibilityActions;
@property(nonatomic, readwrite) FlutterPlatformViewIdentifier platformViewId;
@property(nonatomic, readwrite) int32_t headingLevel;
@end

@implementation FlutterSemanticsNodeInfo

- (instancetype)init {
  if (self = [super init]) {
    _flags.struct_size = sizeof(FlutterSemanticsFlags);
    _rect = CGRectZero;
    _transform = CATransform3DIdentity;
    _label = @"";
    _labelAttributes = @[];
    _hint = @"";
    _hintAttributes = @[];
    _value = @"";
    _valueAttributes = @[];
    _increasedValue = @"";
    _decreasedValue = @"";
    _tooltip = @"";
    _identifier = @"";
    _locale = @"";
    _scrollPosition = NAN;
    _scrollExtentMax = NAN;
    _childrenInTraversalOrder = @[];
    _childrenInHitTestOrder = @[];
    _customAccessibilityActions = @[];
    _platformViewId = -1;
  }
  return self;
}

// Sets every property of this object to its value in `other`.
- (void)setPropertiesFromNodeInfo:(FlutterSemanticsNodeInfo*)other {
  _uid = other->_uid;
  _flags = other->_flags;
  _actions = other->_actions;
  _rect = other->_rect;
  _transform = other->_transform;
  _label = [other->_label copy];
  _labelAttributes = [other->_labelAttributes copy];
  _hint = [other->_hint copy];
  _hintAttributes = [other->_hintAttributes copy];
  _value = [other->_value copy];
  _valueAttributes = [other->_valueAttributes copy];
  _increasedValue = [other->_increasedValue copy];
  _decreasedValue = [other->_decreasedValue copy];
  _tooltip = [other->_tooltip copy];
  _identifier = [other->_identifier copy];
  _locale = [other->_locale copy];
  _scrollPosition = other->_scrollPosition;
  _scrollExtentMax = other->_scrollExtentMax;
  _childrenInTraversalOrder = [other->_childrenInTraversalOrder copy];
  _childrenInHitTestOrder = [other->_childrenInHitTestOrder copy];
  _customAccessibilityActions = [other->_customAccessibilityActions copy];
  _platformViewId = other->_platformViewId;
  _headingLevel = other->_headingLevel;
}

- (BOOL)hasAction:(FlutterSemanticsAction)action {
  return (_actions & action) != 0;
}

- (BOOL)isPlatformViewNode {
  return _platformViewId > -1;
}

#pragma mark - NSCopying

- (id)copyWithZone:(nullable NSZone*)zone {
  // An immutable object is its own copy.
  if ([self isMemberOfClass:[FlutterSemanticsNodeInfo class]]) {
    return self;
  }
  FlutterSemanticsNodeInfo* copy = [[FlutterSemanticsNodeInfo allocWithZone:zone] init];
  [copy setPropertiesFromNodeInfo:self];
  return copy;
}

#pragma mark - NSMutableCopying

- (id)mutableCopyWithZone:(nullable NSZone*)zone {
  FlutterMutableSemanticsNodeInfo* copy =
      [[FlutterMutableSemanticsNodeInfo allocWithZone:zone] init];
  [copy setPropertiesFromNodeInfo:self];
  return copy;
}

@end

@implementation FlutterMutableSemanticsNodeInfo

// `FlutterSemanticsNodeInfo` implements the accessors.
@dynamic uid;
@dynamic flags;
@dynamic actions;
@dynamic rect;
@dynamic transform;
@dynamic label;
@dynamic labelAttributes;
@dynamic hint;
@dynamic hintAttributes;
@dynamic value;
@dynamic valueAttributes;
@dynamic increasedValue;
@dynamic decreasedValue;
@dynamic tooltip;
@dynamic identifier;
@dynamic locale;
@dynamic scrollPosition;
@dynamic scrollExtentMax;
@dynamic childrenInTraversalOrder;
@dynamic childrenInHitTestOrder;
@dynamic customAccessibilityActions;
@dynamic platformViewId;
@dynamic headingLevel;

@end
