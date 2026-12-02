// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "flutter/shell/platform/darwin/ios/framework/Source/SemanticsObject.h"

#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPlatformViews_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterSemanticsScrollView.h"

FLUTTER_ASSERT_ARC

namespace {

flutter::SemanticsAction GetSemanticsActionForScrollDirection(
    UIAccessibilityScrollDirection direction) {
  // To describe the vertical scroll direction, UIAccessibilityScrollDirection uses the
  // direction the scroll bar moves in and SemanticsAction uses the direction the finger
  // moves in. However, the horizontal scroll direction matches the SemanticsAction direction.
  // That is way the following maps vertical opposite of the SemanticsAction, but the horizontal
  // maps directly.
  switch (direction) {
    case UIAccessibilityScrollDirectionRight:
    case UIAccessibilityScrollDirectionPrevious:  // TODO(abarth): Support RTL using
                                                  // _node.textDirection.
      return flutter::SemanticsAction::kScrollRight;
    case UIAccessibilityScrollDirectionLeft:
    case UIAccessibilityScrollDirectionNext:  // TODO(abarth): Support RTL using
                                              // _node.textDirection.
      return flutter::SemanticsAction::kScrollLeft;
    case UIAccessibilityScrollDirectionUp:
      return flutter::SemanticsAction::kScrollDown;
    case UIAccessibilityScrollDirectionDown:
      return flutter::SemanticsAction::kScrollUp;
  }
  FML_DCHECK(false);  // Unreachable
  return flutter::SemanticsAction::kScrollUp;
}

SkM44 GetGlobalTransform(SemanticsObject* reference) {
  SkM44 globalTransform = [reference node].transform;
  for (SemanticsObject* parent = [reference parent]; parent; parent = parent.parent) {
    globalTransform = parent.node.transform * globalTransform;
  }
  return globalTransform;
}

SkPoint ApplyTransform(SkPoint& point, const SkM44& transform) {
  SkV4 vector = transform.map(point.x(), point.y(), 0, 1);
  return SkPoint::Make(vector.x / vector.w, vector.y / vector.w);
}

CGPoint ConvertPointToGlobal(SemanticsObject* reference, CGPoint local_point) {
  UIView* containerView = [reference bridgeView];
  if (!containerView) {
    return CGPointZero;
  }
  SkM44 globalTransform = GetGlobalTransform(reference);
  SkPoint point = SkPoint::Make(local_point.x, local_point.y);
  point = ApplyTransform(point, globalTransform);
  // `rect` is in the physical pixel coordinate system. iOS expects the accessibility frame in
  // the logical pixel coordinate system. Therefore, we divide by the `scale` (pixel ratio) to
  // convert.
  UIScreen* screen = containerView.window.screen;
  // Screen can be nil if the FlutterView is covered by another native view.
  CGFloat scale = (screen ?: UIScreen.mainScreen).scale;
  auto result = CGPointMake(point.x() / scale, point.y() / scale);
  return [containerView convertPoint:result toView:nil];
}

CGRect ConvertRectToGlobal(SemanticsObject* reference, CGRect local_rect) {
  UIView* containerView = [reference bridgeView];
  if (!containerView) {
    return CGRectZero;
  }
  SkM44 globalTransform = GetGlobalTransform(reference);

  SkPoint quad[4] = {
      SkPoint::Make(local_rect.origin.x, local_rect.origin.y),                          // top left
      SkPoint::Make(local_rect.origin.x + local_rect.size.width, local_rect.origin.y),  // top right
      SkPoint::Make(local_rect.origin.x + local_rect.size.width,
                    local_rect.origin.y + local_rect.size.height),  // bottom right
      SkPoint::Make(local_rect.origin.x,
                    local_rect.origin.y + local_rect.size.height)  // bottom left
  };
  for (auto& point : quad) {
    point = ApplyTransform(point, globalTransform);
  }
  SkRect rect;
  NSCAssert(rect.setBoundsCheck({quad, 4}), @"Transformed points can't form a rect");
  rect.setBounds({quad, 4});

  // `rect` is in the physical pixel coordinate system. iOS expects the accessibility frame in
  // the logical pixel coordinate system. Therefore, we divide by the `scale` (pixel ratio) to
  // convert.
  UIScreen* screen = containerView.window.screen;
  // Screen can be nil if the FlutterView is covered by another native view.
  CGFloat scale = (screen ?: UIScreen.mainScreen).scale;
  auto result =
      CGRectMake(rect.x() / scale, rect.y() / scale, rect.width() / scale, rect.height() / scale);
  return UIAccessibilityConvertFrameToScreenCoordinates(result, containerView);
}

int ScrollableSemanticsActions() {
  if (@available(iOS 27.0, *)) {
    return flutter::kScrollableSemanticsActions |
           static_cast<int32_t>(flutter::SemanticsAction::kScrollToOffset);
  } else {
    return flutter::kScrollableSemanticsActions;
  }
}

}  // namespace

@interface UIAccessibilityElement (FlutterAccessibilityPrivate)
- (nullable id)_accessibilityHitTest:(CGPoint)point withEvent:(nullable UIEvent*)event;
@end

@interface FlutterSwitchSemanticsObject ()
@property(nonatomic, retain, readonly) UISwitch* nativeSwitch;
@end

@implementation FlutterSwitchSemanticsObject

- (instancetype)initWithBridge:(fml::WeakPtr<flutter::AccessibilityBridgeIos>)bridge
                           uid:(int32_t)uid {
  self = [super initWithBridge:bridge uid:uid];
  if (self) {
    _nativeSwitch = [[UISwitch alloc] init];
  }
  return self;
}

- (NSMethodSignature*)methodSignatureForSelector:(SEL)sel {
  NSMethodSignature* result = [super methodSignatureForSelector:sel];
  if (!result) {
    result = [self.nativeSwitch methodSignatureForSelector:sel];
  }
  return result;
}

- (void)forwardInvocation:(NSInvocation*)anInvocation {
  anInvocation.target = self.nativeSwitch;
  [anInvocation invoke];
}

- (NSString*)accessibilityValue {
  self.nativeSwitch.on = self.node.flags.isToggled == flutter::SemanticsTristate::kTrue ||
                         self.node.flags.isChecked == flutter::SemanticsCheckState::kTrue;

  if (!self.bridge) {
    return nil;
  } else {
    return self.nativeSwitch.accessibilityValue;
  }
}

- (UIAccessibilityTraits)accessibilityTraits {
  self.nativeSwitch.enabled = self.node.flags.isEnabled == flutter::SemanticsTristate::kTrue;

  return self.nativeSwitch.accessibilityTraits;
}

@end  // FlutterSwitchSemanticsObject

@interface FlutterScrollableSemanticsObject ()
@property(nonatomic) FlutterSemanticsScrollView* scrollView;
- (UIView*)reattachScrollViewToCurrentBridgeView;
- (void)updateScrollViewForCurrentBridgeView;
- (void)updateScrollViewGeometry;
@end

@implementation FlutterScrollableSemanticsObject

- (instancetype)initWithBridge:(fml::WeakPtr<flutter::AccessibilityBridgeIos>)bridge
                           uid:(int32_t)uid {
  self = [super initWithBridge:bridge uid:uid];
  if (self) {
    _scrollView = [[FlutterSemanticsScrollView alloc] initWithSemanticsObject:self];
    [_scrollView setShowsHorizontalScrollIndicator:NO];
    [_scrollView setShowsVerticalScrollIndicator:NO];
    [_scrollView setContentInset:UIEdgeInsetsZero];
    [_scrollView setContentInsetAdjustmentBehavior:UIScrollViewContentInsetAdjustmentNever];
    [self reattachScrollViewToCurrentBridgeView];
  }
  return self;
}

- (void)dealloc {
  [_scrollView removeFromSuperview];
}

- (void)accessibilityBridgeDidFinishUpdate {
  [self updateScrollViewForCurrentBridgeView];
}

- (void)accessibilityBridgeDidChangeView {
  [self updateScrollViewForCurrentBridgeView];
}

- (id)nativeAccessibility {
  return _scrollView;
}

- (BOOL)isAccessibilityElement {
  if (@available(iOS 27.0, *)) {
    if ([self hasChildren]) {
      return NO;
    }
  }
  return [super isAccessibilityElement];
}

- (id)accessibilityContainer {
  if (@available(iOS 27.0, *)) {
    if (!self.bridge) {
      return nil;
    }
    // `FlutterScrollableSemanticsObject` itself does not appear in the UIKit
    // accessibility tree (`nativeAccessibility` is `self.scrollView`), so UIKit
    // queries `[self.scrollView accessibilityContainer]` instead when this node is
    // a leaf. This method is only called by the bridge when this node acts as a
    // container for children or is the root semantics node.
    FML_DCHECK([self hasChildren] || self.uid == kRootNodeId);
    return self.scrollView;
  } else {
    return [super accessibilityContainer];
  }
}

// private methods

- (UIView*)reattachScrollViewToCurrentBridgeView {
  UIView* view = self.bridgeView;
  if (_scrollView.superview != view) {
    [_scrollView removeFromSuperview];
    [view addSubview:_scrollView];
  }
  return view;
}

- (void)updateScrollViewForCurrentBridgeView {
  UIView* view = [self reattachScrollViewToCurrentBridgeView];
  if (view) {
    [self updateScrollViewGeometry];
  }
}

- (void)updateScrollViewGeometry {
  // In order to make iOS think this UIScrollView is scrollable, the following
  // requirements must be true:
  // 1. contentSize must be bigger than the frame size.
  // 2. Consistent with a regular UIScrollView, either isAccessibilityElement
  //    returns YES (when it has no children) or it acts as an accessibility
  //    container for its children.
  //
  // Once the requirements are met, the iOS uses contentOffset to determine
  // what scroll actions are available. e.g. If the view scrolls vertically and
  // contentOffset is 0.0, only the scroll down action is available.
  _scrollView.frame = self.accessibilityFrame;
  _scrollView.contentSize = [self contentSizeInternal];
  // See the documentation on `isDoingSystemScrolling`.
  if (!_scrollView.isDoingSystemScrolling) {
    [_scrollView setContentOffset:self.contentOffsetInternal animated:NO];
  }
}

- (float)scrollExtentMax {
  if (!self.bridge) {
    return 0.0f;
  }
  float scrollExtentMax = self.node.scrollExtentMax;
  if (isnan(scrollExtentMax)) {
    scrollExtentMax = 0.0f;
  } else if (!isfinite(scrollExtentMax)) {
    scrollExtentMax = kScrollExtentMaxForInf + [self scrollPosition];
  }
  return scrollExtentMax;
}

- (float)scrollPosition {
  if (!self.bridge) {
    return 0.0f;
  }
  float scrollPosition = self.node.scrollPosition;
  if (isnan(scrollPosition)) {
    scrollPosition = 0.0f;
  }
  NSCAssert(isfinite(scrollPosition), @"The scrollPosition must not be infinity");
  return scrollPosition;
}

- (CGSize)contentSizeInternal {
  CGRect result;
  const SkRect& rect = self.node.rect;

  if (self.node.actions & flutter::kVerticalScrollSemanticsActions) {
    result = CGRectMake(rect.x(), rect.y(), rect.width(), rect.height() + [self scrollExtentMax]);
  } else if (self.node.actions & flutter::kHorizontalScrollSemanticsActions) {
    result = CGRectMake(rect.x(), rect.y(), rect.width() + [self scrollExtentMax], rect.height());
  } else {
    result = CGRectMake(rect.x(), rect.y(), rect.width(), rect.height());
  }
  return ConvertRectToGlobal(self, result).size;
}

- (CGPoint)contentOffsetInternal {
  CGPoint result;
  CGPoint origin = _scrollView.frame.origin;
  const SkRect& rect = self.node.rect;
  if (self.node.actions & flutter::kVerticalScrollSemanticsActions) {
    result = ConvertPointToGlobal(self, CGPointMake(rect.x(), rect.y() + [self scrollPosition]));
  } else if (self.node.actions & flutter::kHorizontalScrollSemanticsActions) {
    result = ConvertPointToGlobal(self, CGPointMake(rect.x() + [self scrollPosition], rect.y()));
  } else {
    result = origin;
  }
  return CGPointMake(result.x - origin.x, result.y - origin.y);
}

@end  // FlutterScrollableSemanticsObject

@implementation FlutterCustomAccessibilityAction {
}
@end

@interface SemanticsObject ()
@property(nonatomic) SemanticsObjectContainer* container;

/** Should only be called in conjunction with setting child/parent relationship. */
@property(nonatomic, weak, readwrite) SemanticsObject* parent;

@end

@implementation SemanticsObject {
  fml::WeakPtr<flutter::AccessibilityBridgeIos> _weakBridge;
  NSMutableArray<SemanticsObject*>* _children;
  NSMutableArray<SemanticsObject*>* _childrenInHitTestOrder;
  BOOL _inDealloc;
}

#pragma mark - Designated initializers

- (instancetype)initWithBridge:(fml::WeakPtr<flutter::AccessibilityBridgeIos>)bridge
                           uid:(int32_t)uid {
  FML_DCHECK(bridge) << "bridge must be set";
  FML_DCHECK(uid >= kRootNodeId);
  flutter::AccessibilityBridgeIos* accessibility_bridge = bridge.get();
  if (!accessibility_bridge) {
    return nil;
  }
  // Initialize with the UIView as the container.
  // The UIView will not necessarily be accessibility parent for this object.
  // The bridge informs the OS of the actual structure via
  // `accessibilityContainer` and `accessibilityElementAtIndex`.
  UIView* accessibilityContainer =
      accessibility_bridge->AccessibilityElementInitializationContainer();
  self = [super initWithAccessibilityContainer:accessibilityContainer];

  if (self) {
    _weakBridge = bridge;
    _uid = uid;
    _children = [[NSMutableArray alloc] init];
    _childrenInHitTestOrder = [[NSMutableArray alloc] init];
  }

  return self;
}

- (void)dealloc {
  // Set parent and children parents to nil explicitly in dealloc.
  // -[UIAccessibilityElement dealloc] has in the past called into -accessibilityContainer
  // and self.children. There have also been crashes related to iOS
  // accessing methods during dealloc, and there's a lag before the tree changes.
  // See https://github.com/flutter/engine/pull/4602 and
  // https://github.com/flutter/engine/pull/27786.
  for (SemanticsObject* child in _children) {
    if (child.parent == self) {
      child.parent = nil;
    }
  }
  [_children removeAllObjects];

  _parent = nil;
  _inDealloc = YES;
}

#pragma mark - Semantic object property accesser

- (NSArray<SemanticsObject*>*)children {
  if (_inDealloc) {
    return nil;
  }
  return [_children copy];
}

- (void)setChildren:(NSArray<SemanticsObject*>*)children {
  for (SemanticsObject* child in _children) {
    if (child.parent == self) {
      child.parent = nil;
    }
  }
  _children = [children mutableCopy];
  for (SemanticsObject* child in _children) {
    child.parent = self;
  }
}

- (NSArray<SemanticsObject*>*)childrenInHitTestOrder {
  return [_childrenInHitTestOrder copy];
}

- (void)setChildrenInHitTestOrder:(NSArray<SemanticsObject*>*)childrenInHitTestOrder {
  _childrenInHitTestOrder = [childrenInHitTestOrder mutableCopy];
}

- (BOOL)hasChildren {
  return [self.children count] != 0;
}

#pragma mark - Semantic object method

- (flutter::AccessibilityBridgeIos*)bridge {
  return _weakBridge.get();
}

- (UIView*)bridgeView {
  flutter::AccessibilityBridgeIos* bridge = [self bridge];
  return bridge ? bridge->ViewIfLoaded() : nil;
}

- (void)setSemanticsNode:(const flutter::SemanticsNode*)node {
  _node = *node;
}

- (void)accessibilityBridgeDidFinishUpdate { /* Do nothing by default */
}

- (void)accessibilityBridgeDidChangeView { /* Do nothing by default */
}

/**
 * Whether calling `setSemanticsNode:` with `node` would cause a layout change.
 */
- (BOOL)nodeWillCauseLayoutChange:(const flutter::SemanticsNode*)node {
  return self.node.rect != node->rect || self.node.transform != node->transform;
}

/**
 * Whether calling `setSemanticsNode:` with `node` would cause a scroll event.
 */
- (BOOL)nodeWillCauseScroll:(const flutter::SemanticsNode*)node {
  return !isnan(self.node.scrollPosition) && !isnan(node->scrollPosition) &&
         self.node.scrollPosition != node->scrollPosition;
}

/**
 * Whether calling `setSemanticsNode:` with `node` should trigger an
 * announcement.
 */
- (BOOL)nodeShouldTriggerAnnouncement:(const flutter::SemanticsNode*)node {
  // The node dropped the live region flag, if it ever had one.
  if (!node || !node->flags.isLiveRegion) {
    return NO;
  }

  // The node has gained a new live region flag, always announce.
  if (!self.node.flags.isLiveRegion) {
    return YES;
  }

  // The label has updated, and the new node has a live region flag.
  return self.node.label != node->label;
}

- (void)replaceChildAtIndex:(NSInteger)index withChild:(SemanticsObject*)child {
  SemanticsObject* oldChild = _children[index];
  oldChild.parent = nil;
  child.parent = self;
  [_children replaceObjectAtIndex:index withObject:child];
}

- (void)replaceChildInHitTestOrder:(SemanticsObject*)oldChild withChild:(SemanticsObject*)child {
  NSUInteger hitTestIndex = _childrenInHitTestOrder
                                ? [_childrenInHitTestOrder indexOfObjectIdenticalTo:oldChild]
                                : NSNotFound;
  if (hitTestIndex != NSNotFound) {
    [_childrenInHitTestOrder replaceObjectAtIndex:hitTestIndex withObject:child];
  }
}

- (NSString*)routeName {
  // Returns the first non-null and non-empty semantic label of a child
  // with an NamesRoute flag. Otherwise returns nil.
  if (self.node.flags.namesRoute) {
    NSString* newName = self.accessibilityLabel;
    if (newName != nil && [newName length] > 0) {
      return newName;
    }
  }
  if ([self hasChildren]) {
    for (SemanticsObject* child in self.children) {
      NSString* newName = [child routeName];
      if (newName != nil && [newName length] > 0) {
        return newName;
      }
    }
  }
  return nil;
}

- (id)nativeAccessibility {
  return self;
}

- (NSAttributedString*)createAttributedStringFromString:(NSString*)string
                                         withAttributes:
                                             (const flutter::StringAttributes&)attributes {
  NSMutableAttributedString* attributedString =
      [[NSMutableAttributedString alloc] initWithString:string];
  for (const auto& attribute : attributes) {
    NSRange range = NSMakeRange(attribute->start, attribute->end - attribute->start);
    switch (attribute->type) {
      case flutter::StringAttributeType::kLocale: {
        std::shared_ptr<flutter::LocaleStringAttribute> locale_attribute =
            std::static_pointer_cast<flutter::LocaleStringAttribute>(attribute);
        NSDictionary* attributeDict = @{
          UIAccessibilitySpeechAttributeLanguage : @(locale_attribute->locale.data()),
        };
        [attributedString setAttributes:attributeDict range:range];
        break;
      }
      case flutter::StringAttributeType::kSpellOut: {
        NSDictionary* attributeDict = @{
          UIAccessibilitySpeechAttributeSpellOut : @YES,
        };
        [attributedString setAttributes:attributeDict range:range];
        break;
      }
    }
  }
  return attributedString;
}

- (void)showOnScreen {
  flutter::AccessibilityBridgeIos* bridge = self.bridge;
  if (!bridge) {
    return;
  }
  bridge->DispatchSemanticsAction(self.uid, flutter::SemanticsAction::kShowOnScreen);
}

#pragma mark - UIAccessibility overrides

- (BOOL)isAccessibilityElement {
  if (!self.bridge) {
    return false;
  }

  // Note: hit detection will only apply to elements that report
  // -isAccessibilityElement of YES. The framework will continue scanning the
  // entire element tree looking for such a hit.

  //  We enforce in the framework that no other useful semantics are merged with these nodes.
  if (self.node.flags.scopesRoute) {
    return false;
  }

  return [self isFocusable];
}

- (NSString*)accessibilityLanguage {
  flutter::AccessibilityBridgeIos* bridge = self.bridge;
  if (!bridge) {
    return nil;
  }

  if (!self.node.locale.empty()) {
    return @(self.node.locale.data());
  }
  return bridge->GetDefaultLocale();
}

- (bool)isFocusable {
  // If the node is scrollable AND hidden OR
  // The node has a label, value, or hint OR
  // The node has non-scrolling related actions.
  //
  // The kIsHidden flag set with the scrollable flag means this node is now
  // hidden but still is a valid target for a11y focus in the tree, e.g. a list
  // item that is currently off screen but the a11y navigation needs to know
  // about.
  return (self.node.flags.hasImplicitScrolling && self.node.flags.isHidden) ||
         !self.node.label.empty() || !self.node.value.empty() || !self.node.hint.empty() ||
         (self.node.actions & ~ScrollableSemanticsActions()) != 0;
}

- (void)collectRoutes:(NSMutableArray<SemanticsObject*>*)edges {
  if (self.node.flags.scopesRoute) {
    [edges addObject:self];
  }
  if ([self hasChildren]) {
    for (SemanticsObject* child in self.children) {
      [child collectRoutes:edges];
    }
  }
}

- (BOOL)onCustomAccessibilityAction:(FlutterCustomAccessibilityAction*)action {
  flutter::AccessibilityBridgeIos* bridge = self.bridge;
  if (!bridge) {
    return NO;
  }
  if (!self.node.HasAction(flutter::SemanticsAction::kCustomAction)) {
    return NO;
  }
  int32_t action_id = action.uid;
  std::vector<uint8_t> args;
  args.push_back(3);  // type=int32.
  args.push_back(action_id);
  args.push_back(action_id >> 8);
  args.push_back(action_id >> 16);
  args.push_back(action_id >> 24);
  bridge->DispatchSemanticsAction(
      self.uid, flutter::SemanticsAction::kCustomAction,
      fml::MallocMapping::Copy(args.data(), args.size() * sizeof(uint8_t)));
  return YES;
}

- (NSString*)accessibilityIdentifier {
  if (!self.bridge) {
    return nil;
  }

  if (self.node.identifier.empty()) {
    return nil;
  }
  return @(self.node.identifier.data());
}

- (NSString*)accessibilityLabel {
  if (!self.bridge) {
    return nil;
  }
  NSString* label = nil;
  if (!self.node.label.empty()) {
    label = @(self.node.label.data());
  }
  if (!self.node.tooltip.empty()) {
    label = label ? [NSString stringWithFormat:@"%@\n%@", label, @(self.node.tooltip.data())]
                  : @(self.node.tooltip.data());
  }
  return label;
}

- (bool)containsPoint:(CGPoint)point {
  // The point is in global coordinates, so use the global rect here.
  return CGRectContainsPoint([self globalRect], point);
}

// Finds the first eligiable semantics object in hit test order.
- (id)search:(CGPoint)point {
  if (@available(iOS 27.0, *)) {
    if (![self containsPoint:point]) {
      return nil;
    }
    // Search children in hit test order.
    for (SemanticsObject* child in _childrenInHitTestOrder) {
      id childSearchResult = [child search:point];
      if (childSearchResult != nil) {
        return childSearchResult;
      }
    }
    // Check if the current semantic object should be returned. Hidden elements
    // (e.g. off-screen or obscured scroll children that still report a non-empty
    // accessibilityFrame for VoiceOver linear navigation) cannot gain focus via
    // touch exploration.
    if (!self.node.flags.isHidden && [self isAccessibilityElement]) {
      return self.nativeAccessibility;
    }
    return nil;
  } else {
    // Search children in hit test order.
    for (SemanticsObject* child in _childrenInHitTestOrder) {
      if ([child containsPoint:point]) {
        id childSearchResult = [child search:point];
        if (childSearchResult != nil) {
          return childSearchResult;
        }
      }
    }
    // Check if the current semantic object should be returned.
    if ([self containsPoint:point] && [self isFocusable]) {
      return self.nativeAccessibility;
    }
    return nil;
  }
}

// iOS uses this method to determine the hittest results when users touch
// explore in VoiceOver.
//
// For overlapping UIAccessibilityElements (e.g. a stack) in IOS, the focus
// goes to the smallest object before IOS 16, but to the top-left object in
// IOS 16. Overrides this method to focus the first eligiable semantics
// object in hit test order.
//
// `point` is in the local coordinate space of `bridgeView` (`FlutterView`),
// because UIKit only converts hit-test points when traversing into a `UIView`
// or `CALayer` child and passes `bridgeView`'s local coordinates unchanged to
// non-view accessibility elements (`SemanticsObjectContainer` / `SemanticsObject`).
//
// TODO(LongCatIsLooong): Replace this private override with a public equivalent.
// https://github.com/flutter/flutter/issues/195775.
- (id)_accessibilityHitTest:(CGPoint)point withEvent:(UIEvent*)event {
  if (@available(iOS 27.0, *)) {
    UIView* containerView = [self bridgeView];
    if (!containerView) {
      return nil;
    }
    CGPoint globalPoint = UIAccessibilityConvertFrameToScreenCoordinates(
                              CGRectMake(point.x, point.y, 0, 0), containerView)
                              .origin;
    return [self search:globalPoint];
  } else {
    if (!self.bridge) {
      return nil;
    }
    return [self search:point];
  }
}

// iOS calls this method when this item is swipe-to-focusd in VoiceOver.
- (BOOL)accessibilityScrollToVisible {
  [self showOnScreen];
  return YES;
}

// iOS calls this method when this item is swipe-to-focusd in VoiceOver.
- (BOOL)accessibilityScrollToVisibleWithChild:(id)child {
  if ([child isKindOfClass:[SemanticsObject class]]) {
    [child showOnScreen];
    return YES;
  }
  return NO;
}

- (NSAttributedString*)accessibilityAttributedLabel {
  NSString* label = self.accessibilityLabel;
  if (label.length == 0) {
    return nil;
  }
  return [self createAttributedStringFromString:label withAttributes:self.node.labelAttributes];
}

- (NSString*)accessibilityHint {
  if (!self.bridge) {
    return nil;
  }

  if (self.node.hint.empty()) {
    return nil;
  }
  return @(self.node.hint.data());
}

- (NSAttributedString*)accessibilityAttributedHint {
  NSString* hint = [self accessibilityHint];
  if (hint.length == 0) {
    return nil;
  }
  return [self createAttributedStringFromString:hint withAttributes:self.node.hintAttributes];
}

- (NSString*)accessibilityValue {
  if (!self.bridge) {
    return nil;
  }

  if (!self.node.value.empty()) {
    return @(self.node.value.data());
  }

  // iOS does not announce values of native radio buttons.
  if (self.node.flags.isInMutuallyExclusiveGroup) {
    return nil;
  }

  // FlutterSwitchSemanticsObject should supercede these conditionals.

  if (self.node.flags.isToggled == flutter::SemanticsTristate::kTrue ||
      self.node.flags.isChecked == flutter::SemanticsCheckState::kTrue) {
    return @"1";
  } else if (self.node.flags.isToggled == flutter::SemanticsTristate::kFalse ||
             self.node.flags.isChecked == flutter::SemanticsCheckState::kFalse) {
    return @"0";
  }

  return nil;
}

- (NSAttributedString*)accessibilityAttributedValue {
  NSString* value = [self accessibilityValue];
  if (value.length == 0) {
    return nil;
  }
  return [self createAttributedStringFromString:value withAttributes:self.node.valueAttributes];
}

- (CGRect)accessibilityFrame {
  if (!self.bridge) {
    return CGRectZero;
  }
  if (@available(iOS 27.0, *)) {
    return [self globalRect];
  } else {
    if (self.node.flags.isHidden) {
      return [super accessibilityFrame];
    }
    return [self globalRect];
  }
}

- (CGRect)globalRect {
  const SkRect& rect = self.node.rect;
  CGRect localRect = CGRectMake(rect.x(), rect.y(), rect.width(), rect.height());
  return ConvertRectToGlobal(self, localRect);
}

#pragma mark - UIAccessibilityElement protocol

- (void)setAccessibilityContainer:(id)container {
  // Explicit noop.  The containers are calculated lazily in `accessibilityContainer`.
  // See also: https://github.com/flutter/flutter/issues/54366
}

- (id)accessibilityContainer {
  if (_inDealloc) {
    // In iOS9, `accessibilityContainer` will be called by `[UIAccessibilityElementSuperCategory
    // dealloc]` during `[super dealloc]`. And will crash when accessing `_children` which has
    // called `[_children release]` in `[SemanticsObject dealloc]`.
    // https://github.com/flutter/flutter/issues/87247
    return nil;
  }

  if (!self.bridge) {
    return nil;
  }

  if ([self hasChildren] || self.uid == kRootNodeId) {
    if (self.container == nil) {
      self.container = [[SemanticsObjectContainer alloc] initWithSemanticsObject:self];
    }
    return self.container;
  }
  if (self.parent == nil) {
    // This can happen when we have released the accessibility tree but iOS is
    // still holding onto our objects. iOS can take some time before it
    // realizes that the tree has changed.
    return nil;
  }
  return self.parent.accessibilityContainer;
}

#pragma mark - UIAccessibilityAction overrides

- (BOOL)accessibilityActivate {
  flutter::AccessibilityBridgeIos* bridge = self.bridge;
  if (!bridge) {
    return NO;
  }
  if (!self.node.HasAction(flutter::SemanticsAction::kTap)) {
    // Prevent sliders to receive a regular tap which will change the value.
    //
    // This is needed because it causes slider to select to middle if it
    // does not have a semantics tap.
    if (self.node.flags.isSlider) {
      return YES;
    }
    return NO;
  }
  bridge->DispatchSemanticsAction(self.uid, flutter::SemanticsAction::kTap);
  return YES;
}

- (void)accessibilityIncrement {
  flutter::AccessibilityBridgeIos* bridge = self.bridge;
  if (!bridge) {
    return;
  }
  if (self.node.HasAction(flutter::SemanticsAction::kIncrease)) {
    self.node.value = self.node.increasedValue;
    bridge->DispatchSemanticsAction(self.uid, flutter::SemanticsAction::kIncrease);
  }
}

- (void)accessibilityDecrement {
  flutter::AccessibilityBridgeIos* bridge = self.bridge;
  if (!bridge) {
    return;
  }
  if (self.node.HasAction(flutter::SemanticsAction::kDecrease)) {
    self.node.value = self.node.decreasedValue;
    bridge->DispatchSemanticsAction(self.uid, flutter::SemanticsAction::kDecrease);
  }
}

- (BOOL)accessibilityScroll:(UIAccessibilityScrollDirection)direction {
  flutter::AccessibilityBridgeIos* bridge = self.bridge;
  if (!bridge) {
    return NO;
  }
  flutter::SemanticsAction action = GetSemanticsActionForScrollDirection(direction);
  if (!self.node.HasAction(action)) {
    return NO;
  }
  bridge->DispatchSemanticsAction(self.uid, action);
  return YES;
}

- (BOOL)accessibilityPerformEscape {
  flutter::AccessibilityBridgeIos* bridge = self.bridge;
  if (!bridge) {
    return NO;
  }
  if (!self.node.HasAction(flutter::SemanticsAction::kDismiss)) {
    return NO;
  }
  bridge->DispatchSemanticsAction(self.uid, flutter::SemanticsAction::kDismiss);
  return YES;
}

#pragma mark UIAccessibilityFocus overrides

- (void)accessibilityElementDidBecomeFocused {
  flutter::AccessibilityBridgeIos* bridge = self.bridge;
  if (!bridge) {
    return;
  }
  bridge->AccessibilityObjectDidBecomeFocused(self.uid);
  if (self.node.flags.isHidden || self.node.flags.isHeader) {
    [self showOnScreen];
  }
  if (self.node.HasAction(flutter::SemanticsAction::kDidGainAccessibilityFocus)) {
    bridge->DispatchSemanticsAction(self.uid, flutter::SemanticsAction::kDidGainAccessibilityFocus);
  }
}

- (void)accessibilityElementDidLoseFocus {
  flutter::AccessibilityBridgeIos* bridge = self.bridge;
  if (!bridge) {
    return;
  }
  bridge->AccessibilityObjectDidLoseFocus(self.uid);
  if (self.node.HasAction(flutter::SemanticsAction::kDidLoseAccessibilityFocus)) {
    bridge->DispatchSemanticsAction(self.uid, flutter::SemanticsAction::kDidLoseAccessibilityFocus);
  }
}

- (BOOL)accessibilityRespondsToUserInteraction {
  if (self.node.flags.isAccessibilityFocusBlocked) {
    return false;
  }

  // Return true only if the node contains actions other than system, scroll, or
  // dismiss actions.
  if ((self.node.actions & ~(flutter::kSystemActions | ScrollableSemanticsActions() |
                             static_cast<int32_t>(flutter::SemanticsAction::kDismiss))) != 0) {
    return true;
  }

  if (!self.node.customAccessibilityActions.empty()) {
    return true;
  }

  return false;
}

@end

@implementation FlutterSemanticsObject

#pragma mark - Designated initializers

- (instancetype)initWithBridge:(fml::WeakPtr<flutter::AccessibilityBridgeIos>)bridge
                           uid:(int32_t)uid {
  self = [super initWithBridge:bridge uid:uid];
  return self;
}

#pragma mark - UIAccessibility overrides

- (UIAccessibilityTraits)accessibilityTraits {
  UIAccessibilityTraits traits = UIAccessibilityTraitNone;
  if (self.node.HasAction(flutter::SemanticsAction::kIncrease) ||
      self.node.HasAction(flutter::SemanticsAction::kDecrease)) {
    traits |= UIAccessibilityTraitAdjustable;
  }
  // This should also capture radio buttons.
  if (self.node.flags.isToggled != flutter::SemanticsTristate::kNone ||
      self.node.flags.isChecked != flutter::SemanticsCheckState::kNone) {
    traits |= UIAccessibilityTraitButton;
  }
  if (self.node.flags.isSelected == flutter::SemanticsTristate::kTrue) {
    traits |= UIAccessibilityTraitSelected;
  }
  if (self.node.flags.isButton) {
    traits |= UIAccessibilityTraitButton;
  }
  if (self.node.flags.isEnabled == flutter::SemanticsTristate::kFalse) {
    traits |= UIAccessibilityTraitNotEnabled;
  }
  if (self.node.headingLevel > 0) {
    // VoiceOver treats UIAccessibilityTraitHeader as heading.
    traits |= UIAccessibilityTraitHeader;
  }
  if (self.node.flags.isImage) {
    traits |= UIAccessibilityTraitImage;
  }
  if (self.node.flags.isLiveRegion) {
    traits |= UIAccessibilityTraitUpdatesFrequently;
  }
  if (self.node.flags.isLink) {
    traits |= UIAccessibilityTraitLink;
  }
  if (traits == UIAccessibilityTraitNone && ![self hasChildren] &&
      self.accessibilityLabel.length != 0 && !self.node.flags.isTextField) {
    traits = UIAccessibilityTraitStaticText;
  }
  return traits;
}

@end

@interface FlutterPlatformViewSemanticsContainer ()
@property(nonatomic, weak) UIView* platformView;
@end

@implementation FlutterPlatformViewSemanticsContainer

- (instancetype)initWithBridge:(fml::WeakPtr<flutter::AccessibilityBridgeIos>)bridge
                           uid:(int32_t)uid
                  platformView:(nonnull FlutterTouchInterceptingView*)platformView {
  if (self = [super initWithBridge:bridge uid:uid]) {
    _platformView = platformView;
    [platformView setFlutterAccessibilityContainer:self];
  }
  return self;
}

- (id)nativeAccessibility {
  return self.platformView;
}

@end

@implementation SemanticsObjectContainer {
}

#pragma mark - initializers

- (instancetype)initWithSemanticsObject:(SemanticsObject*)semanticsObject {
  FML_DCHECK(semanticsObject) << "semanticsObject must be set";
  flutter::AccessibilityBridgeIos* accessibility_bridge = semanticsObject.bridge;
  if (!accessibility_bridge) {
    return nil;
  }
  // Initialize with the UIView as the container.
  // The UIView will not necessarily be accessibility parent for this object.
  // The bridge informs the OS of the actual structure via
  // `accessibilityContainer` and `accessibilityElementAtIndex`.
  UIView* accessibilityContainer =
      accessibility_bridge->AccessibilityElementInitializationContainer();
  self = [super initWithAccessibilityContainer:accessibilityContainer];

  if (self) {
    _semanticsObject = semanticsObject;
  }

  return self;
}

#pragma mark - UIAccessibilityContainer overrides

- (NSInteger)accessibilityElementCount {
  return self.semanticsObject.children.count + 1;
}

- (nullable id)accessibilityElementAtIndex:(NSInteger)index {
  if (index < 0 || index >= [self accessibilityElementCount]) {
    return nil;
  }
  if (index == 0) {
    return self.semanticsObject.nativeAccessibility;
  }

  SemanticsObject* child = self.semanticsObject.children[index - 1];

  if ([child hasChildren]) {
    return child.accessibilityContainer;
  }
  return child.nativeAccessibility;
}

- (NSInteger)indexOfAccessibilityElement:(id)element {
  if (element == self.semanticsObject.nativeAccessibility) {
    return 0;
  }

  NSArray<SemanticsObject*>* children = self.semanticsObject.children;
  for (size_t i = 0; i < [children count]; i++) {
    SemanticsObject* child = children[i];
    if ((![child hasChildren] && child.nativeAccessibility == element) ||
        ([child hasChildren] && [child accessibilityContainer] == element)) {
      return i + 1;
    }
  }
  return NSNotFound;
}

#pragma mark - UIAccessibilityElement protocol

- (BOOL)isAccessibilityElement {
  return NO;
}

- (CGRect)accessibilityFrame {
  // For OverlayPortals, the child element is sometimes outside the bounds of the parent
  // Even if it's marked accessible, VoiceControl labels will not appear if it's too
  // spatially distant. Set the frame to be the max screen size so all children are guaraenteed
  // to be contained.
  //
  // Prefer the screen that the view is on. Fallback to main screen if not available (e.g. the
  // Flutter view hasn't been added to any screen).
  UIScreen* screen = self.semanticsObject.bridgeView.window.windowScene.screen;
  return (screen ?: UIScreen.mainScreen).bounds;
}

- (id)accessibilityContainer {
  return ([self.semanticsObject uid] == kRootNodeId)
             ? self.semanticsObject.bridgeView
             : self.semanticsObject.parent.accessibilityContainer;
}

#pragma mark - UIAccessibilityAction overrides

- (BOOL)accessibilityScroll:(UIAccessibilityScrollDirection)direction {
  return [self.semanticsObject accessibilityScroll:direction];
}

- (id)_accessibilityHitTest:(CGPoint)point withEvent:(UIEvent*)event {
  if (@available(iOS 27.0, *)) {
    return [self.semanticsObject _accessibilityHitTest:point withEvent:event];
  } else {
    if ([UIAccessibilityElement instancesRespondToSelector:_cmd]) {
      return [super _accessibilityHitTest:point withEvent:event];
    }
    return nil;
  }
}

@end
