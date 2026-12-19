// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERSEMANTICSNODEINFO_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERSEMANTICSNODEINFO_H_

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

#include "flutter/shell/platform/embedder/embedder.h"

NS_ASSUME_NONNULL_BEGIN

/// An attribute of a range of one of the strings of a semantics node.
///
/// This class holds the same information as `flutter::StringAttribute`, without engine types. It is
/// modelled on `FlutterStringAttribute` in the embedder API.
@interface FlutterSemanticsStringAttributeInfo : NSObject

/// How assistive technologies should announce the range.
@property(nonatomic, readonly) FlutterStringAttributeType type;

/// The range of the string that the attribute applies to, in UTF-16 code units.
@property(nonatomic, readonly) NSRange range;

/// The locale of the range, as a BCP 47 language tag.
///
/// This is only set for locale attributes, and is nil for all others.
@property(nonatomic, readonly, copy, nullable) NSString* locale;

- (instancetype)init NS_UNAVAILABLE;

+ (instancetype)spellOutAttributeWithRange:(NSRange)range;
+ (instancetype)localeAttributeWithRange:(NSRange)range locale:(NSString*)locale;

@end

/// The data of one node of the semantics tree.
///
/// This class holds the fields of `flutter::SemanticsNode` that the iOS embedder reads, without
/// engine types. It is modelled on `FlutterSemanticsNode2` in the embedder API, and differs from it
/// in two fields that `FlutterSemanticsNode2` cannot yet represent: `transform` is a 4x4 matrix,
/// and `locale` is the locale of the node.
///
/// Instances of this class are immutable. Use `FlutterMutableSemanticsNodeInfo` to build one.
@interface FlutterSemanticsNodeInfo : NSObject <NSCopying, NSMutableCopying>

/// The ID of the node, which is unique in its tree.
@property(nonatomic, readonly) int32_t uid;

/// The flags of the node.
@property(nonatomic, readonly) FlutterSemanticsFlags flags;

/// The actions that the node supports, as a bitmask of `FlutterSemanticsAction` values.
@property(nonatomic, readonly) FlutterSemanticsAction actions;

/// The bounding box of the node, in the node's own coordinate system.
@property(nonatomic, readonly) CGRect rect;

/// The transform from the node's coordinate system to that of its parent.
@property(nonatomic, readonly) CATransform3D transform;

/// A description of the node. Empty if the node has none.
@property(nonatomic, readonly, copy) NSString* label;

/// The attributes of ranges of `label`.
@property(nonatomic, readonly, copy) NSArray<FlutterSemanticsStringAttributeInfo*>* labelAttributes;

/// A description of the result of performing an action on the node. Empty if the node has none.
@property(nonatomic, readonly, copy) NSString* hint;

/// The attributes of ranges of `hint`.
@property(nonatomic, readonly, copy) NSArray<FlutterSemanticsStringAttributeInfo*>* hintAttributes;

/// A description of the current value of the node. Empty if the node has none.
@property(nonatomic, readonly, copy) NSString* value;

/// The attributes of ranges of `value`.
@property(nonatomic, readonly, copy) NSArray<FlutterSemanticsStringAttributeInfo*>* valueAttributes;

/// The value that `value` will have after the increase action. Empty if the node has none.
@property(nonatomic, readonly, copy) NSString* increasedValue;

/// The value that `value` will have after the decrease action. Empty if the node has none.
@property(nonatomic, readonly, copy) NSString* decreasedValue;

/// A description of the node that is shown on hover or long press. Empty if the node has none.
@property(nonatomic, readonly, copy) NSString* tooltip;

/// An identifier for the node that is used in tests. Empty if the node has none.
@property(nonatomic, readonly, copy) NSString* identifier;

/// The locale of the node's content, as a BCP 47 language tag. Empty if the node has none.
@property(nonatomic, readonly, copy) NSString* locale;

/// The scroll position of the node, in logical pixels. NaN if the node does not scroll.
@property(nonatomic, readonly) double scrollPosition;

/// The maximum in-range value of `scrollPosition`. NaN if the node does not scroll.
@property(nonatomic, readonly) double scrollExtentMax;

/// The IDs of the children of the node, in traversal order.
@property(nonatomic, readonly, copy) NSArray<NSNumber*>* childrenInTraversalOrder;

/// The IDs of the children of the node, in hit-test order.
@property(nonatomic, readonly, copy) NSArray<NSNumber*>* childrenInHitTestOrder;

/// The IDs of the custom accessibility actions of the node.
@property(nonatomic, readonly, copy) NSArray<NSNumber*>* customAccessibilityActions;

/// The ID of the platform view that the node represents. -1 if it does not represent one.
@property(nonatomic, readonly) FlutterPlatformViewIdentifier platformViewId;

/// The heading level of the node, from 1 to 6. 0 if the node is not a heading.
@property(nonatomic, readonly) int32_t headingLevel;

/// Whether the node supports `action`.
- (BOOL)hasAction:(FlutterSemanticsAction)action;

/// Whether the node represents a platform view.
- (BOOL)isPlatformViewNode;

@end

/// A `FlutterSemanticsNodeInfo` whose properties can be set.
///
/// A new instance has no flags, actions, strings or children, an empty rect and an identity
/// transform. It does not scroll and does not represent a platform view.
@interface FlutterMutableSemanticsNodeInfo : FlutterSemanticsNodeInfo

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

NS_ASSUME_NONNULL_END

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_FLUTTERSEMANTICSNODEINFO_H_
