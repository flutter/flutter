// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "flutter/shell/platform/darwin/ios/framework/Source/accessibility_bridge.h"

#import <QuartzCore/QuartzCore.h>

#include <utility>

#include "flutter/fml/logging.h"
#import "flutter/shell/platform/darwin/ios/InternalFlutterSwift/InternalFlutterSwift.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterEngine_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterViewController_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/TextInputSemanticsObject.h"
#import "flutter/shell/platform/darwin/ios/platform_view_ios.h"

#include "flutter/common/constants.h"

#pragma GCC diagnostic error "-Wundeclared-selector"

FLUTTER_ASSERT_ARC

namespace flutter {
namespace {

class DefaultIosDelegate : public AccessibilityBridge::IosDelegate {
 public:
  bool IsFlutterViewControllerPresentingModalViewController(
      FlutterViewController* view_controller) override {
    if (view_controller) {
      return view_controller.isPresentingViewController;
    } else {
      return false;
    }
  }

  void PostAccessibilityNotification(UIAccessibilityNotifications notification,
                                     id argument) override {
    UIAccessibilityPostNotification(notification, argument);
  }
};
// How long a replacement focus target stays valid after its list lost the
// focused child. VoiceOver can take a few frames to acknowledge the change.
constexpr double kScrollFocusTimeoutSeconds = 1.0;

bool HasVerticalScrollActions(const flutter::SemanticsNode& node) {
  return (node.actions & flutter::kVerticalScrollSemanticsActions) != 0;
}

// Returns the vertical scrollable that owns `item`, preferring one whose scroll
// position changed in this update. A node can also disappear without the list
// scrolling, for example when a data refresh drops an item, so the nearest
// vertical scrollable is kept as a fallback.
SemanticsObject* ScrollingAncestor(SemanticsObject* item, const SemanticsNodeUpdates& updates) {
  if (!item) {
    return nil;
  }
  SemanticsObject* scrollable = nil;
  for (SemanticsObject* parent = item.parent; parent; parent = parent.parent) {
    auto update = updates.find(parent.uid);
    if (update != updates.end() && HasVerticalScrollActions(update->second) &&
        [parent nodeWillCauseScroll:&update->second]) {
      return parent;
    }
    if ([parent isKindOfClass:[FlutterScrollableSemanticsObject class]]) {
      if (!scrollable && (parent.node.actions & flutter::kVerticalScrollSemanticsActions)) {
        scrollable = parent;
      }
      break;
    }
  }
  return scrollable;
}

// The visible part of `list`, clipped by the root and by any scrollable ancestor
// so that items hidden behind a header are not picked.
CGRect ScrollViewport(SemanticsObject* list, SemanticsObject* root) {
  CGRect viewport = CGRectIntersection(list.accessibilityFrame, root.accessibilityFrame);
  for (SemanticsObject* parent = list; parent; parent = parent.parent) {
    if (parent.node.flags.isHidden) {
      return CGRectNull;
    }
    if ([parent isKindOfClass:[FlutterScrollableSemanticsObject class]]) {
      viewport = CGRectIntersection(viewport, parent.accessibilityFrame);
    }
  }
  return viewport;
}

// Picks the focusable descendant closest to the middle of the viewport, which is
// the item least likely to leave the screen while the layout settles.
SemanticsObject* VisibleScrollTarget(SemanticsObject* list, CGRect viewport) {
  if (CGRectIsEmpty(viewport)) {
    return nil;
  }
  SemanticsObject* best = nil;
  CGFloat bestDistance = CGFLOAT_MAX;
  NSMutableArray<SemanticsObject*>* pending = [list.children mutableCopy];
  while (pending.count > 0) {
    SemanticsObject* item = pending.lastObject;
    [pending removeLastObject];
    if (item.node.flags.isHidden || [item isKindOfClass:[FlutterScrollableSemanticsObject class]]) {
      continue;
    }
    if (item.isAccessibilityElement) {
      CGRect visible = CGRectIntersection(viewport, item.accessibilityFrame);
      if (!CGRectIsEmpty(visible)) {
        CGFloat distance = fabs(CGRectGetMidY(visible) - CGRectGetMidY(viewport));
        if (distance < bestDistance) {
          best = item;
          bestDistance = distance;
        }
      }
    }
    // The children getter returns nil while a node is being deallocated.
    if (item.children) {
      [pending addObjectsFromArray:item.children];
    }
  }
  return best;
}

// Whether `item` is still a focusable child of `list`.
bool IsFocusableChildOf(SemanticsObject* item, SemanticsObject* list, SemanticsObject* root) {
  if (!item.isAccessibilityElement || item.node.flags.isHidden) {
    return false;
  }
  if (CGRectIsEmpty(CGRectIntersection(ScrollViewport(list, root), item.accessibilityFrame))) {
    return false;
  }
  for (SemanticsObject* node = item; node; node = node.parent) {
    if (node == list) {
      return true;
    }
    if ([node isKindOfClass:[FlutterScrollableSemanticsObject class]]) {
      break;
    }
  }
  return false;
}
}  // namespace

AccessibilityBridge::AccessibilityBridge(
    FlutterViewController* view_controller,
    PlatformViewIOS* platform_view,
    __weak FlutterPlatformViewsController* platform_views_controller,
    std::unique_ptr<IosDelegate> ios_delegate)
    : view_controller_(view_controller),
      accessibility_element_init_container_([[UIView alloc] initWithFrame:CGRectZero]),
      platform_view_(platform_view),
      platform_views_controller_(platform_views_controller),
      objects_([[NSMutableDictionary alloc] init]),
      previous_routes_({}),
      ios_delegate_(ios_delegate ? std::move(ios_delegate)
                                 : std::make_unique<DefaultIosDelegate>()),
      weak_factory_(this) {
  accessibility_channel_ = [[FlutterBasicMessageChannel alloc]
         initWithName:@"flutter/accessibility"
      binaryMessenger:platform_view->GetOwnerViewController().engine.binaryMessenger
                codec:[FlutterStandardMessageCodec sharedInstance]];
  fml::WeakPtr<AccessibilityBridge> weak_self = GetWeakPtr();
  [accessibility_channel_ setMessageHandler:^(id message, FlutterReply reply) {
    if (weak_self) {
      weak_self->HandleEvent((NSDictionary*)message);
    }
    reply(nil);
  }];
}

AccessibilityBridge::~AccessibilityBridge() {
  [accessibility_channel_ setMessageHandler:nil];
  clearState();
}

void AccessibilityBridge::SetViewController(FlutterViewController* viewController,
                                            FlutterView* previousView) {
  if (viewController) {
    FML_DCHECK(viewController.platformViewsController == platform_views_controller_)
        << "A reattached FlutterViewController must belong to the same FlutterEngine.";
  }
  view_controller_ = viewController;
  UIView* currentView = ViewIfLoaded();
  if (previousView != currentView) {
    ClearAccessibilityElementsIfOwnedByBridge(previousView);
  }
  UpdateAccessibilityElementsForCurrentView();
  NotifySemanticsObjectsViewChanged();
}

UIView<UITextInput>* AccessibilityBridge::textInputView() {
  return [[platform_view_->GetOwnerViewController().engine textInputPlugin] textInputView];
}

bool AccessibilityBridge::HasSemantics() const {
  return objects_[@(kRootNodeId)] != nil;
}

void AccessibilityBridge::AccessibilityObjectDidBecomeFocused(int32_t id) {
  pending_scroll_list_id_ = kSemanticObjectIdInvalid;
  pending_scroll_target_id_ = kSemanticObjectIdInvalid;
  pending_scroll_deadline_ = 0;
  last_focused_semantics_object_id_ = id;
  [accessibility_channel_ sendMessage:@{@"type" : @"didGainFocus", @"nodeId" : @(id)}];
}

void AccessibilityBridge::AccessibilityObjectDidLoseFocus(int32_t id) {
  if (last_focused_semantics_object_id_ == id) {
    last_focused_semantics_object_id_ = kSemanticObjectIdInvalid;
  }
}

void AccessibilityBridge::UpdateSemantics(
    flutter::SemanticsNodeUpdates nodes,
    const flutter::CustomAccessibilityActionUpdates& actions) {
  // Capture the scrollable that owns the focused node before the tree is
  // rebuilt. Once the object is removed it can no longer be reached.
  SemanticsObject* focused = objects_[@(last_focused_semantics_object_id_)];
  SemanticsObject* scrolling_list = ScrollingAncestor(focused, nodes);
  BOOL layoutChanged = NO;
  BOOL scrollOccured = NO;
  BOOL needsAnnouncement = NO;
  for (const auto& entry : actions) {
    const flutter::CustomAccessibilityAction& action = entry.second;
    actions_[action.id] = action;
  }
  // The semantics cache is updated even while the owner view is not loaded. UIKit
  // accessibility notifications are only useful once there is a loaded view with
  // accessibility elements to inspect.
  BOOL shouldPostAccessibilityNotifications =
      view_controller_ && ViewIfLoaded() &&
      !ios_delegate_->IsFlutterViewControllerPresentingModalViewController(view_controller_);
  for (const auto& entry : nodes) {
    const flutter::SemanticsNode& node = entry.second;
    SemanticsObject* object = GetOrCreateObject(node.id, nodes);
    layoutChanged = layoutChanged || [object nodeWillCauseLayoutChange:&node];
    scrollOccured = scrollOccured || [object nodeWillCauseScroll:&node];
    needsAnnouncement = [object nodeShouldTriggerAnnouncement:&node];
    [object setSemanticsNode:&node];
    NSUInteger newChildCountInTraversalOrder = node.childrenInTraversalOrder.size();
    NSMutableArray* newChildren =
        [[NSMutableArray alloc] initWithCapacity:newChildCountInTraversalOrder];
    for (NSUInteger i = 0; i < newChildCountInTraversalOrder; ++i) {
      SemanticsObject* child = GetOrCreateObject(node.childrenInTraversalOrder[i], nodes);
      [newChildren addObject:child];
    }
    NSUInteger newChildCountInHitTestOrder = node.childrenInHitTestOrder.size();
    NSMutableArray* newChildrenInHitTestOrder =
        [[NSMutableArray alloc] initWithCapacity:newChildCountInHitTestOrder];
    for (NSUInteger i = 0; i < newChildCountInHitTestOrder; ++i) {
      SemanticsObject* child = GetOrCreateObject(node.childrenInHitTestOrder[i], nodes);
      [newChildrenInHitTestOrder addObject:child];
    }
    object.children = newChildren;
    object.childrenInHitTestOrder = newChildrenInHitTestOrder;
    if (!node.customAccessibilityActions.empty()) {
      NSMutableArray<FlutterCustomAccessibilityAction*>* accessibilityCustomActions =
          [[NSMutableArray alloc] init];
      for (int32_t action_id : node.customAccessibilityActions) {
        auto found = actions_.find(action_id);
        if (found == actions_.end()) {
          // The framework hasn't sent an action with this ID, so it has no label.
          continue;
        }
        const flutter::CustomAccessibilityAction& action = found->second;
        if (action.overrideId != -1) {
          // iOS does not support overriding standard actions, so we ignore any
          // custom actions that have an override id provided.
          continue;
        }
        NSString* label = @(action.label.data());
        SEL selector = @selector(onCustomAccessibilityAction:);
        FlutterCustomAccessibilityAction* customAction =
            [[FlutterCustomAccessibilityAction alloc] initWithName:label
                                                            target:object
                                                          selector:selector];
        customAction.uid = action_id;
        [accessibilityCustomActions addObject:customAction];
      }
      object.accessibilityCustomActions = accessibilityCustomActions;
    } else {
      // The node has no custom actions.
      // Remove any that a previous update set on the object.
      object.accessibilityCustomActions = nil;
    }

    if (needsAnnouncement && shouldPostAccessibilityNotifications) {
      // Try to be more polite - iOS 11+ supports
      // UIAccessibilitySpeechAttributeQueueAnnouncement which should avoid
      // interrupting system notifications or other elements.
      // Expectation: roughly match the behavior of polite announcements on
      // Android.
      NSString* announcement = [[NSString alloc] initWithUTF8String:object.node.label.c_str()];
      ios_delegate_->PostAccessibilityNotification(
          UIAccessibilityAnnouncementNotification,
          [[NSAttributedString alloc] initWithString:announcement
                                          attributes:@{
                                            UIAccessibilitySpeechAttributeQueueAnnouncement : @YES
                                          }]);
    }
  }

  SemanticsObject* root = objects_[@(kRootNodeId)];

  bool routeChanged = false;
  SemanticsObject* lastAdded = nil;

  if (root) {
    UpdateAccessibilityElementsForCurrentView();
    NSMutableArray<SemanticsObject*>* newRoutes = [[NSMutableArray alloc] init];
    [root collectRoutes:newRoutes];
    // Finds the last route that is not in the previous routes.
    for (SemanticsObject* route in newRoutes) {
      if (std::find(previous_routes_.begin(), previous_routes_.end(), [route uid]) ==
          previous_routes_.end()) {
        lastAdded = route;
      }
    }
    // If all the routes are in the previous route, get the last route.
    if (lastAdded == nil && [newRoutes count] > 0) {
      int index = [newRoutes count] - 1;
      lastAdded = [newRoutes objectAtIndex:index];
    }
    // There are two cases if lastAdded != nil
    // 1. lastAdded is not in previous routes. In this case,
    //    [lastAdded uid] != previous_route_id_
    // 2. All new routes are in previous routes and
    //    lastAdded = newRoutes.last.
    // In the first case, we need to announce new route. In the second case,
    // we need to announce if one list is shorter than the other.
    if (lastAdded != nil &&
        ([lastAdded uid] != previous_route_id_ || [newRoutes count] != previous_routes_.size())) {
      previous_route_id_ = [lastAdded uid];
      routeChanged = true;
    }
    previous_routes_.clear();
    for (SemanticsObject* route in newRoutes) {
      previous_routes_.push_back([route uid]);
    }
  } else {
    UIView* view = ViewIfLoaded();
    ClearAccessibilityElementsIfOwnedByBridge(view);
  }

  NSMutableArray<NSNumber*>* doomed_uids = [NSMutableArray arrayWithArray:objects_.allKeys];
  if (root) {
    VisitObjectsRecursivelyAndRemove(root, doomed_uids);
  }
  [objects_ removeObjectsForKeys:doomed_uids];
  if (scrolling_list && objects_[@(scrolling_list.uid)] != scrolling_list) {
    // The whole list was replaced, so there is no stable container to stay in.
    scrolling_list = nil;
  }

  for (SemanticsObject* object in objects_.allValues) {
    [object accessibilityBridgeDidFinishUpdate];
  }

  if (!shouldPostAccessibilityNotifications) {
    return;
  }

  layoutChanged = layoutChanged || [doomed_uids count] > 0;

  if (routeChanged) {
    NSString* routeName = [lastAdded routeName];
    ios_delegate_->PostAccessibilityNotification(UIAccessibilityScreenChangedNotification,
                                                 routeName);
  }

  if (layoutChanged) {
    SemanticsObject* lastFocused = [objects_ objectForKey:@(last_focused_semantics_object_id_)];
    if (routeChanged || lastFocused) {
      pending_scroll_list_id_ = kSemanticObjectIdInvalid;
      pending_scroll_target_id_ = kSemanticObjectIdInvalid;
      pending_scroll_deadline_ = 0;
    } else if (scrolling_list) {
      // The focused item left the tree but its list is still here. Stay in the
      // list instead of letting the search restart from the root, which picks
      // the app bar. See https://github.com/flutter/flutter/issues/107487.
      SemanticsObject* target =
          VisibleScrollTarget(scrolling_list, ScrollViewport(scrolling_list, root));
      if (target) {
        pending_scroll_list_id_ = scrolling_list.uid;
        pending_scroll_target_id_ = target.uid;
        pending_scroll_deadline_ = CACurrentMediaTime() + kScrollFocusTimeoutSeconds;
      }
    }
    SemanticsObject* next = FindNextFocusableIfNecessary();
    // Only specify the focus item if the new focus is different, avoiding double focuses on the
    // same item. See: https://github.com/flutter/flutter/issues/104176. If there is a route
    // change, we always refocus.
    ios_delegate_->PostAccessibilityNotification(
        UIAccessibilityLayoutChangedNotification,
        (routeChanged || next != lastFocused) ? next.nativeAccessibility : NULL);
  } else if (scrollOccured) {
    // TODO(chunhtai): figure out what string to use for notification. At this
    // point, it is guarantee the previous focused object is still in the tree
    // so that we don't need to worry about focus lost. (e.g. "Screen 0 of 3")
    ios_delegate_->PostAccessibilityNotification(
        UIAccessibilityPageScrolledNotification,
        FindNextFocusableIfNecessary().nativeAccessibility);
  }
}

void AccessibilityBridge::DispatchSemanticsAction(int32_t node_uid,
                                                  flutter::SemanticsAction action) {
  // TODO(team-ios): Remove implicit view assumption.
  // https://github.com/flutter/flutter/issues/142845
  platform_view_->DispatchSemanticsAction(kFlutterImplicitViewId, node_uid, action, {});
}

void AccessibilityBridge::DispatchSemanticsAction(int32_t node_uid,
                                                  flutter::SemanticsAction action,
                                                  fml::MallocMapping args) {
  // TODO(team-ios): Remove implicit view assumption.
  // https://github.com/flutter/flutter/issues/142845
  platform_view_->DispatchSemanticsAction(kFlutterImplicitViewId, node_uid, action,
                                          std::move(args));
}

static void ReplaceSemanticsObject(SemanticsObject* oldObject,
                                   SemanticsObject* newObject,
                                   NSMutableDictionary<NSNumber*, SemanticsObject*>* objects) {
  // `newObject` should represent the same id as `oldObject`.
  FML_DCHECK(oldObject.node.id == newObject.uid);
  NSNumber* nodeId = @(oldObject.node.id);
  SemanticsObject* parent = oldObject.parent;
  NSUInteger positionInChildlist = [parent.children indexOfObjectIdenticalTo:oldObject];
  oldObject.children = @[];
  oldObject.childrenInHitTestOrder = @[];
  [parent replaceChildAtIndex:positionInChildlist withChild:newObject];
  // Hit-test and traversal orders can differ, so match the old object by identity.
  [parent replaceChildInHitTestOrder:oldObject withChild:newObject];
  [objects removeObjectForKey:nodeId];
  objects[nodeId] = newObject;
}

static SemanticsObject* CreateObject(const flutter::SemanticsNode& node,
                                     const fml::WeakPtr<AccessibilityBridge>& weak_ptr) {
  if (node.flags.isTextField && !node.flags.isReadOnly) {
    // Text fields are backed by objects that implement UITextInput.
    return [[TextInputSemanticsObject alloc] initWithBridge:weak_ptr uid:node.id];
  } else if (!node.flags.isInMutuallyExclusiveGroup &&
             (node.flags.isToggled != flutter::SemanticsTristate::kNone ||
              node.flags.isChecked != flutter::SemanticsCheckState::kNone)) {
    return [[FlutterSwitchSemanticsObject alloc] initWithBridge:weak_ptr uid:node.id];
  } else if (node.flags.hasImplicitScrolling) {
    return [[FlutterScrollableSemanticsObject alloc] initWithBridge:weak_ptr uid:node.id];
  } else if (node.IsPlatformViewNode()) {
    FlutterPlatformViewsController* platformViewsController =
        weak_ptr->GetPlatformViewsController();
    FlutterTouchInterceptingView* touchInterceptingView =
        [platformViewsController flutterTouchInterceptingViewForId:node.platformViewId];
    return [[FlutterPlatformViewSemanticsContainer alloc] initWithBridge:weak_ptr
                                                                     uid:node.id
                                                            platformView:touchInterceptingView];
  } else {
    return [[FlutterSemanticsObject alloc] initWithBridge:weak_ptr uid:node.id];
  }
}

SemanticsObject* AccessibilityBridge::GetOrCreateObject(int32_t uid,
                                                        flutter::SemanticsNodeUpdates& updates) {
  SemanticsObject* object = objects_[@(uid)];
  if (!object) {
    auto newNodeEntry = updates.find(uid);
    if (newNodeEntry != updates.end()) {
      object = CreateObject(newNodeEntry->second, GetWeakPtr());
    } else {
      // The bridge hasn't received a node with this ID.
      // Use an empty node that will be updated in a future update.
      flutter::SemanticsNode node;
      node.id = uid;
      object = CreateObject(node, GetWeakPtr());
      [object setSemanticsNode:&node];
    }
    objects_[@(uid)] = object;
  } else {
    // Existing node case
    // Skip the type check for an object created or replaced earlier in this update. It was
    // created from this update, so it already has the right type. Until `UpdateSemantics`
    // applies the update, it has no node, so its node ID is still the default of 0.
    bool hasNode = object.node.id == uid;
    auto nodeEntry = updates.find(uid);
    if (hasNode && nodeEntry != updates.end()) {
      // There's an update for this node
      flutter::SemanticsNode node = nodeEntry->second;
      if (object.node.flags.isTextField != node.flags.isTextField ||
          object.node.flags.isReadOnly != node.flags.isReadOnly ||
          (object.node.flags.isChecked == flutter::SemanticsCheckState::kNone) !=
              (node.flags.isChecked == flutter::SemanticsCheckState::kNone) ||
          ((object.node.flags.isToggled == flutter::SemanticsTristate::kNone) !=
           (node.flags.isToggled == flutter::SemanticsTristate::kNone)) ||
          object.node.flags.hasImplicitScrolling != node.flags.hasImplicitScrolling

      ) {
        // The node changed its type. In this case, we cannot reuse the existing
        // SemanticsObject implementation. Instead, we replace it with a new
        // instance.
        SemanticsObject* newSemanticsObject = CreateObject(node, GetWeakPtr());
        ReplaceSemanticsObject(object, newSemanticsObject, objects_);
        object = newSemanticsObject;
      }
    }
  }
  return object;
}

void AccessibilityBridge::VisitObjectsRecursivelyAndRemove(SemanticsObject* object,
                                                           NSMutableArray<NSNumber*>* doomed_uids) {
  [doomed_uids removeObject:@(object.uid)];
  for (SemanticsObject* child in [object children])
    VisitObjectsRecursivelyAndRemove(child, doomed_uids);
}

SemanticsObject* AccessibilityBridge::FindNextFocusableIfNecessary() {
  // A layout update may arrive between didLoseFocus and didBecomeFocused.
  // Resolve the pending target before falling back to the root.
  if (pending_scroll_list_id_ != kSemanticObjectIdInvalid) {
    SemanticsObject* list = objects_[@(pending_scroll_list_id_)];
    SemanticsObject* item = objects_[@(pending_scroll_target_id_)];
    if (list && item && CACurrentMediaTime() < pending_scroll_deadline_ &&
        IsFocusableChildOf(item, list, objects_[@(kRootNodeId)])) {
      return item;
    }
    pending_scroll_list_id_ = kSemanticObjectIdInvalid;
    pending_scroll_target_id_ = kSemanticObjectIdInvalid;
    pending_scroll_deadline_ = 0;
  }
  // This property will be -1 if the focus is outside of the flutter
  // application. In this case, we should not refocus anything.
  if (last_focused_semantics_object_id_ == kSemanticObjectIdInvalid) {
    return nil;
  }

  // Tries to refocus the previous focused semantics object to avoid random jumps.
  return FindFirstFocusable(objects_[@(last_focused_semantics_object_id_)]);
}

SemanticsObject* AccessibilityBridge::FindFirstFocusable(SemanticsObject* parent) {
  SemanticsObject* currentObject = parent ?: objects_[@(kRootNodeId)];
  if (!currentObject) {
    return nil;
  }
  if (currentObject.isAccessibilityElement) {
    return currentObject;
  }

  for (SemanticsObject* child in [currentObject children]) {
    SemanticsObject* candidate = FindFirstFocusable(child);
    if (candidate) {
      return candidate;
    }
  }
  return nil;
}

void AccessibilityBridge::HandleEvent(NSDictionary<NSString*, id>* annotatedEvent) {
  NSString* type = annotatedEvent[@"type"];
  if ([type isEqualToString:@"announce"]) {
    NSString* message = annotatedEvent[@"data"][@"message"];
    ios_delegate_->PostAccessibilityNotification(UIAccessibilityAnnouncementNotification, message);
  }
  if ([type isEqualToString:@"focus"]) {
    SemanticsObject* node = objects_[annotatedEvent[@"nodeId"]];
    ios_delegate_->PostAccessibilityNotification(UIAccessibilityLayoutChangedNotification, node);
  }
}

fml::WeakPtr<AccessibilityBridge> AccessibilityBridge::GetWeakPtr() {
  return weak_factory_.GetWeakPtr();
}

bool AccessibilityBridge::AccessibilityElementsWereInstalledByBridge(NSArray* elements) const {
  if (elements.count != 1) {
    return false;
  }
  id element = elements.firstObject;
  SemanticsObject* semanticsObject = nil;
  if ([element isKindOfClass:[SemanticsObjectContainer class]]) {
    semanticsObject = ((SemanticsObjectContainer*)element).semanticsObject;
  } else if ([element isKindOfClass:[FlutterSemanticsScrollView class]]) {
    semanticsObject = ((FlutterSemanticsScrollView*)element).semanticsObject;
  }
  return semanticsObject && semanticsObject.bridge == this;
}

void AccessibilityBridge::ClearAccessibilityElementsIfOwnedByBridge(UIView* view) {
  if (!view) {
    return;
  }
  if (AccessibilityElementsWereInstalledByBridge(view.accessibilityElements)) {
    view.accessibilityElements = nil;
  }
}

void AccessibilityBridge::UpdateAccessibilityElementsForCurrentView() {
  UIView* view = ViewIfLoaded();
  if (!view) {
    return;
  }
  SemanticsObject* root = objects_[@(kRootNodeId)];
  if (!root) {
    view.accessibilityElements = nil;
    return;
  }
  id accessibilityContainer = [root accessibilityContainer];
  if (!accessibilityContainer) {
    view.accessibilityElements = nil;
    return;
  }
  view.accessibilityElements = @[ accessibilityContainer ];
}

void AccessibilityBridge::NotifySemanticsObjectsViewChanged() {
  for (SemanticsObject* object in objects_.allValues) {
    [object accessibilityBridgeDidChangeView];
  }
}

void AccessibilityBridge::clearState() {
  pending_scroll_list_id_ = kSemanticObjectIdInvalid;
  pending_scroll_target_id_ = kSemanticObjectIdInvalid;
  pending_scroll_deadline_ = 0;
  [objects_ removeAllObjects];
  previous_route_id_ = 0;
  previous_routes_.clear();
  view_controller_.viewIfLoaded.accessibilityElements = nil;
}

}  // namespace flutter
