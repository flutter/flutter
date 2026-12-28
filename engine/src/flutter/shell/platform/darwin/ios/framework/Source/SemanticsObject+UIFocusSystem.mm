// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "SemanticsObject.h"

#include <cmath>

#include "flutter/lib/ui/semantics/semantics_node.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterSemanticsScrollView.h"

FLUTTER_ASSERT_ARC

// The SemanticsObject class conforms to UIFocusItem and UIFocusItemContainer
// protocols, so the SemanticsObject tree can also be used to represent
// interactive UI components on screen that can receive UIFocusSystem focus.
//
// Typically, physical key events received by the FlutterViewController is
// first delivered to the framework, but that stopped working for navigation keys
// since iOS 15 when full keyboard access (FKA) is on, because those events are
// consumed by the UIFocusSystem and never dispatched to the UIResponders in the
// application (see
// https://developer.apple.com/documentation/uikit/uikeycommand/3780513-wantspriorityoversystembehavior
// ). FKA relies on the iOS focus engine, to enable FKA on iOS 15+, we use
// SemanticsObject to provide the iOS focus engine with the required hierarchical
// information and geometric context.
//
// The focus engine focus is different from accessibility focus, or even the
// currentFocus of the Flutter FocusManager in the framework. On iOS 15+, FKA
// key events are dispatched to the current iOS focus engine focus (and
// translated to calls such as -[NSObject accessibilityActivate]), while most
// other key events are dispatched to the framework.
@interface SemanticsObject (UIFocusSystem) <UIFocusItem, UIFocusItemContainer>
/// The `UIFocusItem` that represents this SemanticsObject.
///
///  For regular `SemanticsObject`s, this method returns `self`,
///  for `FlutterScrollableSemanticsObject`s, this method returns its scroll view.
- (id<UIFocusItem>)focusItem;
@end

@interface FlutterScrollableSemanticsObject (UIFocusSystem)
/// The scroll offset last reported by the framework, in the scroll view's
/// coordinate space. Implemented in SemanticsObject.mm.
- (CGPoint)contentOffsetInternal;
@end

// Whether the nearest scroll container above `object` supports implicit
// scrolling.
//
// The framework sets `hasImplicitScrolling` on the scrollable's node rather
// than on its children. Stop at the nearest scroll container so that, for
// example, pages of a PageView (which disallows implicit scrolling) nested in
// a ListView are not treated as reachable.
static BOOL IsInImplicitlyScrollingContainer(SemanticsObject* object) {
  for (SemanticsObject* ancestor = object.parent; ancestor; ancestor = ancestor.parent) {
    const flutter::SemanticsNode& node = ancestor.node;
    if (node.flags.hasImplicitScrolling) {
      return YES;
    }
    // Scrollables report a scroll position once laid out, even when they do
    // not allow implicit scrolling.
    if (!std::isnan(node.scrollPosition)) {
      return NO;
    }
  }
  return NO;
}

#pragma mark - Tab navigation

// The focus engine only considers items that are roughly on screen. With Tab
// and Shift+Tab, it therefore skips offscreen items in a scrollable and wraps
// around before reaching the end of the list. To fix that, the object losing
// focus checks the proposed item against the framework's semantics traversal
// order (see -shouldUpdateFocusInContext:). If they differ, it rejects the
// update and requests a focus update to the correct item instead.

static SemanticsObject* RootOf(SemanticsObject* object) {
  SemanticsObject* root = object;
  while (root.parent) {
    root = root.parent;
  }
  return root;
}

static void ClearPendingFocusTarget(SemanticsObject* object) {
  flutter::AccessibilityBridgeIos* bridge = object.bridge;
  if (bridge) {
    bridge->SetPendingFocusTarget(nil);
  }
}

// Whether `object` is still attached to the semantics tree of its bridge,
// with consistent parent/child links all the way to the root node.
static BOOL IsAttached(SemanticsObject* object) {
  if (!object || !object.bridge) {
    return NO;
  }
  SemanticsObject* current = object;
  while (current.parent) {
    SemanticsObject* parent = current.parent;
    if ([parent.children indexOfObjectIdenticalTo:current] == NSNotFound) {
      return NO;
    }
    current = parent;
  }
  return current.uid == kRootNodeId;
}

// The pending Tab navigation target of `object`'s bridge, or nil if there is
// none or it was removed from the semantics tree.
static SemanticsObject* PendingFocusTarget(SemanticsObject* object) {
  flutter::AccessibilityBridgeIos* bridge = object.bridge;
  SemanticsObject* target = bridge ? bridge->GetPendingFocusTarget() : nil;
  if (target && !IsAttached(target)) {
    ClearPendingFocusTarget(object);
    return nil;
  }
  return target;
}

static BOOL IsTabFocusable(SemanticsObject* object) {
  // A scrollable is represented in the focus system by its scroll view, which
  // cannot be focused, so it is never a valid Tab target.
  return object && object.focusItem == object && [object canBecomeFocused];
}

// The first focusable node in `object`'s subtree in pre-order traversal, or nil.
static SemanticsObject* FirstFocusableInSubtree(SemanticsObject* object) {
  if (IsTabFocusable(object)) {
    return object;
  }
  for (SemanticsObject* child in object.children) {
    SemanticsObject* found = FirstFocusableInSubtree(child);
    if (found) {
      return found;
    }
  }
  return nil;
}

// The last focusable node in `object`'s subtree in pre-order traversal, or nil.
static SemanticsObject* LastFocusableInSubtree(SemanticsObject* object) {
  NSArray<SemanticsObject*>* children = object.children;
  for (NSUInteger i = children.count; i > 0; i--) {
    SemanticsObject* found = LastFocusableInSubtree(children[i - 1]);
    if (found) {
      return found;
    }
  }
  return IsTabFocusable(object) ? object : nil;
}

// The next (or previous) focusable object after `object` in the framework's
// semantics traversal order, wrapping around at either end.
static SemanticsObject* FocusableNeighbor(SemanticsObject* object, BOOL forward) {
  if (!IsAttached(object) || !IsTabFocusable(object)) {
    return nil;
  }
  if (forward) {
    // In pre-order, `object`'s descendants come immediately after `object`.
    for (SemanticsObject* child in object.children) {
      SemanticsObject* found = FirstFocusableInSubtree(child);
      if (found) {
        return found;
      }
    }
    // Otherwise walk up and check following siblings of each ancestor.
    SemanticsObject* current = object;
    while (current.parent) {
      SemanticsObject* parent = current.parent;
      NSArray<SemanticsObject*>* siblings = parent.children;
      NSUInteger index = [siblings indexOfObjectIdenticalTo:current];
      if (index == NSNotFound) {
        return nil;
      }
      for (NSUInteger i = index + 1; i < siblings.count; i++) {
        SemanticsObject* found = FirstFocusableInSubtree(siblings[i]);
        if (found) {
          return found;
        }
      }
      current = parent;
    }
    // Reached the end of the tree; wrap around to the first focusable item.
    return FirstFocusableInSubtree(current);
  }

  // Backward: walk up, checking preceding siblings' subtrees (in reverse
  // pre-order) and then each ancestor itself.
  SemanticsObject* current = object;
  while (current.parent) {
    SemanticsObject* parent = current.parent;
    NSArray<SemanticsObject*>* siblings = parent.children;
    NSUInteger index = [siblings indexOfObjectIdenticalTo:current];
    if (index == NSNotFound) {
      return nil;
    }
    for (NSUInteger i = index; i > 0; i--) {
      SemanticsObject* found = LastFocusableInSubtree(siblings[i - 1]);
      if (found) {
        return found;
      }
    }
    if (IsTabFocusable(parent)) {
      return parent;
    }
    current = parent;
  }
  // Reached the start of the tree; wrap around to the last focusable item.
  return LastFocusableInSubtree(current);
}

// Requests a focus update to the pending target.
static void RequestFocusToPendingTarget(SemanticsObject* target) {
  if (target != PendingFocusTarget(target)) {
    return;  // Superseded, completed, or removed.
  }
  // A focus update request only takes effect if the requesting environment
  // contains the focused item. Request it from the root's focus item (which is
  // the scroll view if the root is scrollable), whose
  // preferredFocusEnvironments returns the pending target.
  id<UIFocusEnvironment> rootEnvironment = RootOf(target).focusItem;
  UIFocusSystem* focusSystem = [UIFocusSystem focusSystemForEnvironment:rootEnvironment];
  [focusSystem requestFocusUpdateToEnvironment:rootEnvironment];
  [focusSystem updateFocusIfNeeded];
  // The focus update has been committed (or refused), so do not keep
  // redirecting later focus updates to the target.
  ClearPendingFocusTarget(target);
}

// Records `target` and requests a focus update to it. The target may still be
// offscreen; once it is focused, -didUpdateFocusInContext: asks the framework
// to scroll it into view.
static void MoveFocusTo(SemanticsObject* target) {
  flutter::AccessibilityBridgeIos* bridge = target.bridge;
  if (!bridge) {
    return;
  }
  bridge->SetPendingFocusTarget(target);
  // Wait until the focus engine has finished rejecting the current update.
  // Capture weakly so a torn-down tree is not kept alive by the block.
  __weak SemanticsObject* weakTarget = target;
  dispatch_async(dispatch_get_main_queue(), ^{
    SemanticsObject* strongTarget = weakTarget;
    if (strongTarget) {
      RequestFocusToPendingTarget(strongTarget);
    }
  });
}

@implementation SemanticsObject (UIFocusSystem)

- (id<UIFocusItem>)focusItem {
  return self;
}

#pragma mark - UIFocusEnvironment Conformance

- (void)setNeedsFocusUpdate {
}

- (void)updateFocusIfNeeded {
}

- (BOOL)shouldUpdateFocusInContext:(UIFocusUpdateContext*)context {
  flutter::AccessibilityBridgeIos* bridge = self.bridge;
  if (context.previouslyFocusedItem != self || !bridge || bridge->isVoiceOverRunning()) {
    return YES;
  }

  // Only intercept linear Tab / Shift+Tab navigation; let UIKit handle
  // directional arrow-key moves (Up/Down/Left/Right) and programmatic updates
  // (UIFocusHeadingNone).
  //
  // UIKit sends UIFocusHeadingNext for Tab and UIFocusHeadingPrevious for
  // Shift+Tab. When it believes focus is at the edge of the visible items in a
  // scrollable and tries to wrap around early, it sends UIFocusHeadingFirst
  // (for Tab) or UIFocusHeadingLast (for Shift+Tab) instead. Treat those as
  // forward/backward Tab moves so offscreen items are not skipped.
  const UIFocusHeading kDirectionalHeadings =
      UIFocusHeadingUp | UIFocusHeadingDown | UIFocusHeadingLeft | UIFocusHeadingRight;
  const UIFocusHeading kForwardTabHeadings = UIFocusHeadingNext | UIFocusHeadingFirst;
  const UIFocusHeading kBackwardTabHeadings = UIFocusHeadingPrevious | UIFocusHeadingLast;
  UIFocusHeading heading = context.focusHeading;
  if ((heading & kDirectionalHeadings) != 0) {
    // Directional (arrow-key) focus update. Let system handle it.
    return YES;
  }
  BOOL isForward = (heading & kForwardTabHeadings) != 0;
  BOOL isBackward = (heading & kBackwardTabHeadings) != 0;
  if (!isForward && !isBackward) {
    // Non-Tab (for example, programmatic UIFocusHeadingNone) update. Let system handle it.
    return YES;
  }
  if (isForward && isBackward) {
    // Ambiguous heading combining forward and backward bits. Let system handle it.
    return YES;
  }
  id<UIFocusItem> proposed = context.nextFocusedItem;
  if (proposed && !([proposed isKindOfClass:[SemanticsObject class]] &&
                    ((SemanticsObject*)proposed).bridge == bridge)) {
    // The next focus is not in the same flutter view. Let system handle it.
    return YES;
  }

  SemanticsObject* pending = PendingFocusTarget(self);
  SemanticsObject* expected = FocusableNeighbor(pending ?: self, isForward);
  if (!expected || (!pending && proposed == expected)) {
    // System picked the same target as we expected. Let system handle it.
    return YES;
  }

  // FKA Tab picked the wrong item (for example, wrapping early because the
  // next item is offscreen). Veto the update and request a follow-up update
  // from the root, whose preferredFocusEnvironments points to `expected`.
  MoveFocusTo(expected);
  return NO;
}

// Forwards focus changes made by the iOS focus system (for example, Full
// Keyboard Access) to the framework, mirroring what
// -[SemanticsObject accessibilityElementDidBecomeFocused] does for VoiceOver.
//
// UIKit calls this on every environment in both the previous and the next
// focus chain, so only act when this object is the item that gained or lost
// focus.
- (void)didUpdateFocusInContext:(UIFocusUpdateContext*)context
       withAnimationCoordinator:(UIFocusAnimationCoordinator*)coordinator {
  flutter::AccessibilityBridgeIos* bridge = self.bridge;
  // When VoiceOver is running, the UIAccessibility focus callbacks already
  // dispatch these actions. Avoid duplicates and conflicting focus-loss events
  // when the two focuses diverge.
  if (!bridge || bridge->isVoiceOverRunning()) {
    return;
  }
  // Any completed focus change ends a pending Tab redirect, including focus
  // moving elsewhere by other means (for example, a click).
  if (context.nextFocusedItem == self || context.previouslyFocusedItem == self) {
    ClearPendingFocusTarget(self);
  }
  if (context.nextFocusedItem == self) {
    // The framework scrolls the focused item into view; the focus engine's own
    // scrolling is cancelled (see FlutterSemanticsScrollView). The framework
    // ignores the request if the item is already fully visible.
    if (IsInImplicitlyScrollingContainer(self)) {
      bridge->DispatchSemanticsAction(self.uid, flutter::SemanticsAction::kShowOnScreen);
    }
    if (self.node.HasAction(flutter::SemanticsAction::kFocus)) {
      bridge->DispatchSemanticsAction(self.uid, flutter::SemanticsAction::kFocus);
    }
    if (self.node.HasAction(flutter::SemanticsAction::kDidGainAccessibilityFocus)) {
      bridge->DispatchSemanticsAction(self.uid,
                                      flutter::SemanticsAction::kDidGainAccessibilityFocus);
    }
  } else if (context.previouslyFocusedItem == self) {
    if (self.node.HasAction(flutter::SemanticsAction::kDidLoseAccessibilityFocus)) {
      bridge->DispatchSemanticsAction(self.uid,
                                      flutter::SemanticsAction::kDidLoseAccessibilityFocus);
    }
  }
}

- (id<UIFocusEnvironment>)parentFocusEnvironment {
  // The root SemanticsObject node's parent is the FlutterView.
  return self.parent.focusItem ?: [self bridgeView];
}

- (NSArray<id<UIFocusEnvironment>>*)preferredFocusEnvironments {
  // The root directs a requested focus update to the pending Tab target (see
  // RequestFocusToPendingTarget).
  SemanticsObject* pending = self.parent ? nil : PendingFocusTarget(self);
  return pending ? @[ pending ] : nil;
}

- (id<UIFocusItemContainer>)focusItemContainer {
  return self;
}

#pragma mark - UIFocusItem Conformance

- (BOOL)canBecomeFocused {
  // Hidden nodes inside an implicitly scrolling container are clipped,
  // offscreen items. Keep them focusable so keyboard navigation can reach
  // them; focusing one scrolls it into view (see
  // -didUpdateFocusInContext:withAnimationCoordinator:).
  // Nodes clipped by any other container (e.g. a PageView that disallows
  // implicit scrolling) must not receive focus.
  if (self.node.flags.isHidden && !IsInImplicitlyScrollingContainer(self)) {
    return NO;
  }
  // Supports SemanticsObjects that handle -[NSObject accessibilityActivate] or
  // that explicitly opt in to focus.
  return self.node.HasAction(flutter::SemanticsAction::kTap) ||
         self.node.HasAction(flutter::SemanticsAction::kFocus);
}

// The frame is described in the `coordinateSpace` of the
// `parentFocusEnvironment` (all `parentFocusEnvironment`s are `UIFocusItem`s).
//
// See also the `coordinateSpace` implementation.
// TODO(LongCatIsLooong): use CoreGraphics types.
- (CGRect)frame {
  if (!self.bridge) {
    return CGRectZero;
  }
  SkPoint quad[4] = {SkPoint::Make(self.node.rect.left(), self.node.rect.top()),
                     SkPoint::Make(self.node.rect.left(), self.node.rect.bottom()),
                     SkPoint::Make(self.node.rect.right(), self.node.rect.top()),
                     SkPoint::Make(self.node.rect.right(), self.node.rect.bottom())};

  SkM44 transform = self.node.transform;
  FlutterScrollableSemanticsObject* scrollable;
  for (SemanticsObject* ancestor = self.parent; ancestor; ancestor = ancestor.parent) {
    if ([ancestor isKindOfClass:[FlutterScrollableSemanticsObject class]]) {
      scrollable = (FlutterScrollableSemanticsObject*)ancestor;
      break;
    }
    transform = ancestor.node.transform * transform;
  }

  for (auto& vertex : quad) {
    SkV4 vector = transform.map(vertex.x(), vertex.y(), 0, 1);
    vertex = SkPoint::Make(vector.x / vector.w, vector.y / vector.w);
  }

  SkRect rect;
  rect.setBounds({quad, 4});
  // If this UIFocusItemContainer's coordinateSpace is a UIScrollView, offset
  // the rect by the content offset because the content offset translation is
  // incorporated into the paint transform at different node depth in UIKit
  // and Flutter. In Flutter, the translation is added to the cells
  // while in UIKit the viewport's bounds is manipulated (IOW, each cell's frame
  // in the UIScrollView coordinateSpace does not change when the UIScrollView
  // scrolls).
  //
  // Use the scroll offset reported by the framework rather than the
  // UIScrollView's live `contentOffset`. The cell translations come from the
  // same framework update, so the frame stays correct even if UIKit moves the
  // UIScrollView before the next update.
  if (scrollable) {
    CGPoint contentOffset = scrollable.contentOffsetInternal;
    return CGRectMake(rect.x() + contentOffset.x, rect.y() + contentOffset.y, rect.width(),
                      rect.height());
  }
  CGRect unscaledRect = CGRectMake(rect.x(), rect.y(), rect.width(), rect.height());
  // `rect` could be in physical pixels since the root RenderObject ("RenderView")
  // applies a transform that turns logical pixels to physical pixels. Undo the
  // transform by dividing the coordinates by the screen's scale factor, if this
  // UIFocusItem's reported `coordinateSpace` is the root view (which means this
  // UIFocusItem is not inside of a scroll view).
  //
  // Screen can be nil if the FlutterView is covered by another native view.
  UIView* view = self.bridgeView;
  CGFloat scale = (view.window.screen ?: UIScreen.mainScreen).scale;
  return CGRectMake(unscaledRect.origin.x / scale, unscaledRect.origin.y / scale,
                    unscaledRect.size.width / scale, unscaledRect.size.height / scale);
}

#pragma mark - UIFocusItemContainer Conformance

- (NSArray<id<UIFocusItem>>*)focusItemsInRect:(CGRect)rect {
  // It seems the iOS focus system relies heavily on focusItemsInRect
  // (instead of preferredFocusEnvironments) for directional navigation.
  //
  // The order of the items seems to be important, menus and dialogs become
  // unreachable via FKA if the returned children are organized
  // in hit-test order.
  //
  // This method is only supposed to return items within the given
  // rect but returning everything in the subtree seems to work fine.
  NSMutableArray<id<UIFocusItem>>* reversedItems =
      [[NSMutableArray alloc] initWithCapacity:self.childrenInHitTestOrder.count];
  for (NSUInteger i = 0; i < self.childrenInHitTestOrder.count; ++i) {
    SemanticsObject* child = self.childrenInHitTestOrder[self.childrenInHitTestOrder.count - 1 - i];
    [reversedItems addObject:child.focusItem];
  }
  return reversedItems;
}

- (id<UICoordinateSpace>)coordinateSpace {
  // A regular SemanticsObject uses the same coordinate space as its parent.
  return self.parent.coordinateSpace ?: [self bridgeView];
}

@end

/// Scrollable containers interact with the iOS focus engine using the
/// `UIFocusItemScrollableContainer` protocol. The said protocol (and other focus-related protocols)
/// does not provide means to inform the focus system of layout changes. In order for the focus
/// highlight to update properly as the scroll view scrolls, this implementation incorporates a
/// UIScrollView into the focus hierarchy to workaround the highlight update problem.
///
///  As a result, in the current implementation only scrollable containers and the root node
///  establish their own `coordinateSpace`s. All other `UIFocusItemContainter`s use the same
///  `coordinateSpace` as the containing UIScrollView, or the root `FlutterView`, whichever is
///  closer.
///
/// See also the `frame` method implementation.
#pragma mark - Scrolling

@interface FlutterScrollableSemanticsObject (CoordinateSpace)
@end

@implementation FlutterScrollableSemanticsObject (CoordinateSpace)
- (id<UICoordinateSpace>)coordinateSpace {
  // A scrollable SemanticsObject uses the same coordinate space as the scroll view.
  // This may not work very well in nested scroll views.
  return self.scrollView;
}

- (id<UIFocusItem>)focusItem {
  return self.scrollView;
}

@end

@interface FlutterSemanticsScrollView (UIFocusItemScrollableContainer) <
    UIFocusItemScrollableContainer>
@end

@implementation FlutterSemanticsScrollView (UIFocusItemScrollableContainer)

#pragma mark - FlutterSemanticsScrollView UIFocusItemScrollableContainer Conformance

- (CGSize)visibleSize {
  return self.frame.size;
}

- (BOOL)canBecomeFocused {
  return NO;
}

- (id<UIFocusEnvironment>)parentFocusEnvironment {
  return self.semanticsObject.parentFocusEnvironment;
}

- (NSArray<id<UIFocusEnvironment>>*)preferredFocusEnvironments {
  return self.semanticsObject.preferredFocusEnvironments;
}

- (NSArray<id<UIFocusItem>>*)focusItemsInRect:(CGRect)rect {
  return [self.semanticsObject focusItemsInRect:rect];
}
@end
