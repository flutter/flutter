// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_accessible_node.h"
#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_standard_message_codec.h"

// Maps Flutter semantics actions to ATK actions.
typedef struct {
  FlutterSemanticsAction action;
  const gchar* name;
} ActionData;
static ActionData action_mapping[] = {
    {kFlutterSemanticsActionTap, "Tap"},
    {kFlutterSemanticsActionLongPress, "LongPress"},
    {kFlutterSemanticsActionScrollLeft, "ScrollLeft"},
    {kFlutterSemanticsActionScrollRight, "ScrollRight"},
    {kFlutterSemanticsActionScrollUp, "ScrollUp"},
    {kFlutterSemanticsActionScrollDown, "ScrollDown"},
    {kFlutterSemanticsActionIncrease, "Increase"},
    {kFlutterSemanticsActionDecrease, "Decrease"},
    {kFlutterSemanticsActionShowOnScreen, "ShowOnScreen"},
    {kFlutterSemanticsActionMoveCursorForwardByCharacter,
     "MoveCursorForwardByCharacter"},
    {kFlutterSemanticsActionMoveCursorBackwardByCharacter,
     "MoveCursorBackwardByCharacter"},
    {kFlutterSemanticsActionCopy, "Copy"},
    {kFlutterSemanticsActionCut, "Cut"},
    {kFlutterSemanticsActionPaste, "Paste"},
    {kFlutterSemanticsActionDidGainAccessibilityFocus,
     "DidGainAccessibilityFocus"},
    {kFlutterSemanticsActionDidLoseAccessibilityFocus,
     "DidLoseAccessibilityFocus"},
    {kFlutterSemanticsActionDismiss, "Dismiss"},
    {kFlutterSemanticsActionMoveCursorForwardByWord, "MoveCursorForwardByWord"},
    {kFlutterSemanticsActionMoveCursorBackwardByWord,
     "MoveCursorBackwardByWord"},
    {kFlutterSemanticsActionFocus, "Focus"},
    {kFlutterSemanticsActionExpand, "Expand"},
    {kFlutterSemanticsActionCollapse, "Collapse"},
    {static_cast<FlutterSemanticsAction>(0), nullptr}};

struct FlAccessibleNodePrivate {
  AtkObject parent_instance;

  // Weak reference to the engine this node is created for.
  GWeakRef engine;

  /// The unique identifier of the view to which this node belongs.
  FlutterViewId view_id;

  // Weak reference to the parent node of this one or %NULL.
  GWeakRef parent;

  int32_t node_id;
  gchar* name;
  gint index;
  gint x, y, width, height;
  GPtrArray* actions;
  gsize actions_length;
  GPtrArray* custom_actions;
  GPtrArray* children;
  GPtrArray* children_in_hit_test_order;
  FlutterSemanticsFlags flags;
  int32_t heading_level;
  gchar* identifier;
  gboolean defunct;
};

enum { PROP_0, PROP_ENGINE, PROP_VIEW_ID, PROP_ID, PROP_LAST };

#define FL_ACCESSIBLE_NODE_GET_PRIVATE(node)                          \
  ((FlAccessibleNodePrivate*)fl_accessible_node_get_instance_private( \
      FL_ACCESSIBLE_NODE(node)))

static void fl_accessible_node_component_interface_init(
    AtkComponentIface* iface);
static void fl_accessible_node_action_interface_init(AtkActionIface* iface);
static void fl_accessible_node_text_interface_init(AtkTextIface* iface);
static void fl_accessible_node_image_interface_init(AtkImageIface* iface);

G_DEFINE_TYPE_WITH_CODE(
    FlAccessibleNode,
    fl_accessible_node,
    ATK_TYPE_OBJECT,
    G_ADD_PRIVATE(FlAccessibleNode) G_IMPLEMENT_INTERFACE(
        ATK_TYPE_COMPONENT,
        fl_accessible_node_component_interface_init)
        G_IMPLEMENT_INTERFACE(ATK_TYPE_ACTION,
                              fl_accessible_node_action_interface_init)
            G_IMPLEMENT_INTERFACE(ATK_TYPE_TEXT,
                                  fl_accessible_node_text_interface_init)
                G_IMPLEMENT_INTERFACE(ATK_TYPE_IMAGE,
                                      fl_accessible_node_image_interface_init))

// Returns TRUE if [flags] indicate this element is checkable.
static gboolean is_checkable(FlutterSemanticsFlags flags) {
  return flags.is_checked != kFlutterCheckStateNone ||
         flags.is_toggled != kFlutterTristateNone;
}

// Returns TRUE if [flags] indicate this element is checked.
static gboolean is_checked(FlutterSemanticsFlags flags) {
  return flags.is_checked == kFlutterCheckStateTrue ||
         flags.is_toggled == kFlutterTristateTrue;
}

// Returns TRUE if [flags] indicate this element is focusable.
static gboolean is_focusable(FlutterSemanticsFlags flags) {
  return flags.is_focused != kFlutterTristateNone;
}

// Returns TRUE if [flags] indicate this element is focused.
static gboolean is_focused(FlutterSemanticsFlags flags) {
  return flags.is_focused == kFlutterTristateTrue;
}

// Returns TRUE if [flags] indicate this element is selected.
static gboolean is_selected(FlutterSemanticsFlags flags) {
  return flags.is_selected == kFlutterTristateTrue;
}

// Returns TRUE if [flags] indicate this element is expandable.
static gboolean is_expandable(FlutterSemanticsFlags flags) {
  return flags.is_expanded != kFlutterTristateNone;
}

// Returns TRUE if [flags] indicate this element is expanded.
static gboolean is_expanded(FlutterSemanticsFlags flags) {
  return flags.is_expanded == kFlutterTristateTrue;
}

// Returns TRUE if [flags] indicate this element is enabled.
// Elements that don't declare an enabled state are treated as enabled.
static gboolean is_enabled(FlutterSemanticsFlags flags) {
  return flags.is_enabled != kFlutterTristateFalse;
}

// Returns TRUE if [action] is set in [actions].
static gboolean has_action(FlutterSemanticsAction actions,
                           FlutterSemanticsAction action) {
  return (actions & action) != 0;
}

// Gets the nth action.
static ActionData* get_action(FlAccessibleNodePrivate* priv, gint index) {
  if (index < 0 || static_cast<guint>(index) >= priv->actions->len) {
    return nullptr;
  }
  return static_cast<ActionData*>(g_ptr_array_index(priv->actions, index));
}

// Checks if [action] overrides a standard action rather than adding one.
static gboolean is_override(const FlutterSemanticsCustomAction2* action) {
  return action->override_action != static_cast<FlutterSemanticsAction>(-1);
}

// Gets the nth custom action, which follow the standard actions.
static FlutterSemanticsCustomAction2* get_custom_action(
    FlAccessibleNodePrivate* priv,
    gint index) {
  if (index < 0) {
    return nullptr;
  }
  guint custom_index = index;
  if (custom_index < priv->actions->len) {
    return nullptr;
  }
  custom_index -= priv->actions->len;
  for (guint i = 0; i < priv->custom_actions->len; i++) {
    FlutterSemanticsCustomAction2* action =
        static_cast<FlutterSemanticsCustomAction2*>(
            g_ptr_array_index(priv->custom_actions, i));
    // Overrides describe a standard action.
    if (is_override(action)) {
      continue;
    }
    if (custom_index == 0) {
      return action;
    }
    custom_index--;
  }
  return nullptr;
}

// Gets the hint of the custom action that overrides [action], or nullptr.
static const gchar* get_override_hint(FlAccessibleNodePrivate* priv,
                                      FlutterSemanticsAction action) {
  for (guint i = 0; i < priv->custom_actions->len; i++) {
    FlutterSemanticsCustomAction2* custom_action =
        static_cast<FlutterSemanticsCustomAction2*>(
            g_ptr_array_index(priv->custom_actions, i));
    if (is_override(custom_action) &&
        custom_action->override_action == action) {
      return custom_action->hint;
    }
  }
  return nullptr;
}

static void custom_action_free(FlutterSemanticsCustomAction2* action) {
  g_free(const_cast<gchar*>(action->label));
  g_free(const_cast<gchar*>(action->hint));
  g_free(action);
}

// Checks if [object] is in [children].
static gboolean has_child(GPtrArray* children, AtkObject* object) {
  for (guint i = 0; i < children->len; i++) {
    if (g_ptr_array_index(children, i) == object) {
      return TRUE;
    }
  }

  return FALSE;
}

static void fl_accessible_node_set_property(GObject* object,
                                            guint prop_id,
                                            const GValue* value,
                                            GParamSpec* pspec) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(object);
  switch (prop_id) {
    case PROP_ENGINE:
      g_weak_ref_set(&priv->engine, g_value_get_object(value));
      break;
    case PROP_VIEW_ID:
      priv->view_id = g_value_get_int64(value);
      break;
    case PROP_ID:
      priv->node_id = g_value_get_int(value);
      break;
    default:
      G_OBJECT_WARN_INVALID_PROPERTY_ID(object, prop_id, pspec);
      break;
  }
}

static void fl_accessible_node_dispose(GObject* object) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(object);

  g_weak_ref_clear(&priv->engine);
  g_weak_ref_clear(&priv->parent);
  g_clear_pointer(&priv->name, g_free);
  g_clear_pointer(&priv->identifier, g_free);
  g_clear_pointer(&priv->actions, g_ptr_array_unref);
  g_clear_pointer(&priv->custom_actions, g_ptr_array_unref);
  g_clear_pointer(&priv->children, g_ptr_array_unref);
  g_clear_pointer(&priv->children_in_hit_test_order, g_ptr_array_unref);

  G_OBJECT_CLASS(fl_accessible_node_parent_class)->dispose(object);
}

// Implements AtkObject::get_name.
static const gchar* fl_accessible_node_get_name(AtkObject* accessible) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);
  return priv->name;
}

// Implements AtkObject::get_parent.
static AtkObject* fl_accessible_node_get_parent(AtkObject* accessible) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);
  g_autoptr(AtkObject) parent = ATK_OBJECT(g_weak_ref_get(&priv->parent));
  return parent;
}

// Implements AtkObject::get_index_in_parent.
static gint fl_accessible_node_get_index_in_parent(AtkObject* accessible) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);
  return priv->index;
}

// Implements AtkObject::get_n_children.
static gint fl_accessible_node_get_n_children(AtkObject* accessible) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);
  return priv->children->len;
}

// Implements AtkObject::ref_child.
static AtkObject* fl_accessible_node_ref_child(AtkObject* accessible, gint i) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);

  if (i < 0 || static_cast<guint>(i) >= priv->children->len) {
    return nullptr;
  }

  return ATK_OBJECT(g_object_ref(g_ptr_array_index(priv->children, i)));
}

// Implements AtkObject::get_role.
static AtkRole fl_accessible_node_get_role(AtkObject* accessible) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);
  if (priv->flags.is_button) {
    return ATK_ROLE_PUSH_BUTTON;
  }
  if (priv->flags.is_in_mutually_exclusive_group &&
      priv->flags.is_checked != kFlutterCheckStateNone) {
    return ATK_ROLE_RADIO_BUTTON;
  }
  if (priv->flags.is_checked != kFlutterCheckStateNone) {
    return ATK_ROLE_CHECK_BOX;
  }
  if (priv->flags.is_toggled != kFlutterTristateNone) {
    return ATK_ROLE_TOGGLE_BUTTON;
  }
  if (priv->flags.is_slider) {
    return ATK_ROLE_SLIDER;
  }
  if (priv->flags.is_text_field && priv->flags.is_obscured) {
    return ATK_ROLE_PASSWORD_TEXT;
  }
  if (priv->flags.is_text_field) {
    return ATK_ROLE_TEXT;
  }
  if (priv->heading_level > 0) {
    return ATK_ROLE_HEADING;
  }
  if (priv->flags.is_header) {
    return ATK_ROLE_HEADER;
  }
  if (priv->flags.is_link) {
    return ATK_ROLE_LINK;
  }
  if (priv->flags.is_image) {
    return ATK_ROLE_IMAGE;
  }
  if (priv->flags.has_implicit_scrolling) {
    return ATK_ROLE_SCROLL_PANE;
  }
  // Nodes with only text, e.g. from a Text widget.
  if (priv->children->len == 0 && priv->name != nullptr &&
      priv->name[0] != '\0') {
    return ATK_ROLE_LABEL;
  }

  return ATK_ROLE_PANEL;
}

// Implements AtkObject::get_attributes.
static AtkAttributeSet* fl_accessible_node_get_attributes(
    AtkObject* accessible) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);
  AtkAttributeSet* attributes = nullptr;

  if (priv->heading_level > 0) {
    AtkAttribute* level = g_new(AtkAttribute, 1);
    level->name = g_strdup("level");
    level->value = g_strdup_printf("%d", priv->heading_level);
    attributes = g_slist_prepend(attributes, level);
  }

  if (priv->identifier != nullptr && priv->identifier[0] != '\0') {
    AtkAttribute* id = g_new(AtkAttribute, 1);
    id->name = g_strdup("id");
    id->value = g_strdup(priv->identifier);
    attributes = g_slist_prepend(attributes, id);
  }

  return attributes;
}

// Implements AtkObject::ref_state_set.
static AtkStateSet* fl_accessible_node_ref_state_set(AtkObject* accessible) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(accessible);

  AtkStateSet* state_set = atk_state_set_new();

  if (priv->defunct) {
    atk_state_set_add_state(state_set, ATK_STATE_DEFUNCT);
    return state_set;
  }

  if (!priv->flags.is_obscured) {
    atk_state_set_add_state(state_set, ATK_STATE_SHOWING);
  }
  if (!priv->flags.is_hidden) {
    atk_state_set_add_state(state_set, ATK_STATE_VISIBLE);
  }
  if (is_checkable(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_CHECKABLE);
  }
  if (is_checked(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_CHECKED);
  }
  if (is_focusable(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_FOCUSABLE);
  }
  if (is_focused(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_FOCUSED);
  }
  if (is_selected(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_SELECTED);
  }
  if (is_expandable(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_EXPANDABLE);
  }
  if (is_expanded(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_EXPANDED);
  }
  // Flutter only has one concept of enabled, so set both ATK states from it.
  // ATK_STATE_ENABLED: the element is not disabled ("grayed out").
  // ATK_STATE_SENSITIVE: the user can interact with the element.
  if (is_enabled(priv->flags)) {
    atk_state_set_add_state(state_set, ATK_STATE_ENABLED);
    atk_state_set_add_state(state_set, ATK_STATE_SENSITIVE);
  }
  if (priv->flags.is_read_only) {
    atk_state_set_add_state(state_set, ATK_STATE_READ_ONLY);
  }
  if (priv->flags.is_text_field) {
    atk_state_set_add_state(state_set, ATK_STATE_EDITABLE);
  }

  return state_set;
}

// Implements AtkComponent::get_extents.
static void fl_accessible_node_get_extents(AtkComponent* component,
                                           gint* x,
                                           gint* y,
                                           gint* width,
                                           gint* height,
                                           AtkCoordType coord_type) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(component);

  *x = 0;
  *y = 0;
  g_autoptr(AtkObject) parent = ATK_OBJECT(g_weak_ref_get(&priv->parent));
  if (coord_type != ATK_XY_PARENT && parent != nullptr) {
    atk_component_get_extents(ATK_COMPONENT(parent), x, y, nullptr, nullptr,
                              coord_type);
  }

  *x += priv->x;
  *y += priv->y;
  *width = priv->width;
  *height = priv->height;
}

// Implements AtkComponent::ref_accessible_at_point.
static AtkObject* fl_accessible_node_ref_accessible_at_point(
    AtkComponent* component,
    gint x,
    gint y,
    AtkCoordType coord_type) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(component);

  // Check children in hit test order, so the topmost child is found when
  // children overlap.
  for (guint i = 0; i < priv->children_in_hit_test_order->len; i++) {
    AtkObject* child =
        ATK_OBJECT(g_ptr_array_index(priv->children_in_hit_test_order, i));
    if (atk_component_contains(ATK_COMPONENT(child), x, y, coord_type)) {
      return ATK_OBJECT(g_object_ref(child));
    }
  }

  return nullptr;
}

// Implements AtkComponent::get_layer.
static AtkLayer fl_accessible_node_get_layer(AtkComponent* component) {
  return ATK_LAYER_WIDGET;
}

// Implements AtkAction::do_action.
static gboolean fl_accessible_node_do_action(AtkAction* action, gint i) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(action);

  g_autoptr(FlEngine) engine = FL_ENGINE(g_weak_ref_get(&priv->engine));
  if (engine == nullptr) {
    return FALSE;
  }

  FlutterSemanticsCustomAction2* custom_action = get_custom_action(priv, i);
  if (custom_action != nullptr) {
    g_autoptr(FlValue) id = fl_value_new_int(custom_action->id);
    g_autoptr(FlStandardMessageCodec) codec = fl_standard_message_codec_new();
    g_autoptr(GBytes) message =
        fl_message_codec_encode_message(FL_MESSAGE_CODEC(codec), id, nullptr);
    fl_accessible_node_perform_action(FL_ACCESSIBLE_NODE(action),
                                      kFlutterSemanticsActionCustomAction,
                                      message);
    return TRUE;
  }

  ActionData* data = get_action(priv, i);
  if (data == nullptr) {
    return FALSE;
  }

  fl_accessible_node_perform_action(FL_ACCESSIBLE_NODE(action), data->action,
                                    nullptr);
  return TRUE;
}

// Implements AtkAction::get_n_actions.
static gint fl_accessible_node_get_n_actions(AtkAction* action) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(action);
  gint n_actions = priv->actions->len;
  for (guint i = 0; i < priv->custom_actions->len; i++) {
    FlutterSemanticsCustomAction2* custom_action =
        static_cast<FlutterSemanticsCustomAction2*>(
            g_ptr_array_index(priv->custom_actions, i));
    if (!is_override(custom_action)) {
      n_actions++;
    }
  }
  return n_actions;
}

// Implements AtkAction::get_name.
static const gchar* fl_accessible_node_get_name(AtkAction* action, gint i) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(action);

  FlutterSemanticsCustomAction2* custom_action = get_custom_action(priv, i);
  if (custom_action != nullptr) {
    return custom_action->label;
  }

  ActionData* data = get_action(priv, i);
  if (data == nullptr) {
    return nullptr;
  }

  return data->name;
}

// Implements AtkAction::get_description.
static const gchar* fl_accessible_node_get_description(AtkAction* action,
                                                       gint i) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(action);

  FlutterSemanticsCustomAction2* custom_action = get_custom_action(priv, i);
  if (custom_action != nullptr) {
    return custom_action->label;
  }

  ActionData* data = get_action(priv, i);
  if (data == nullptr) {
    return nullptr;
  }

  return get_override_hint(priv, data->action);
}

// Implements FlAccessibleNode::set_name.
static void fl_accessible_node_set_name_impl(FlAccessibleNode* self,
                                             const gchar* name) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  g_free(priv->name);
  priv->name = g_strdup(name);
}

// Implements FlAccessibleNode::set_extents.
static void fl_accessible_node_set_extents_impl(FlAccessibleNode* self,
                                                gint x,
                                                gint y,
                                                gint width,
                                                gint height) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  priv->x = x;
  priv->y = y;
  priv->width = width;
  priv->height = height;
}

// Check two boolean flags are different, in a way that handles true values
// being different (e.g. 1 and 2).
static bool flag_changed(bool old_flag, bool new_flag) {
  return !old_flag != !new_flag;
}

// Implements FlAccessibleNode::set_flags.
static void fl_accessible_node_set_flags_impl(FlAccessibleNode* self,
                                              FlutterSemanticsFlags* flags) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);

  FlutterSemanticsFlags old_flags = priv->flags;
  priv->flags = *flags;

  if (flag_changed(old_flags.is_obscured, flags->is_obscured)) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_SHOWING,
                                   !flags->is_obscured);
  }
  if (flag_changed(old_flags.is_hidden, flags->is_hidden)) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_VISIBLE,
                                   !flags->is_hidden);
  }
  if (flag_changed(is_checkable(old_flags), is_checkable(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_CHECKABLE,
                                   is_checkable(priv->flags));
  }
  if (flag_changed(is_checked(old_flags), is_checked(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_CHECKED,
                                   is_checked(priv->flags));
  }
  if (flag_changed(is_focusable(old_flags), is_focusable(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_FOCUSABLE,
                                   is_focusable(priv->flags));
  }
  if (flag_changed(is_focused(old_flags), is_focused(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_FOCUSED,
                                   is_focused(priv->flags));
  }
  if (flag_changed(is_selected(old_flags), is_selected(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_SELECTED,
                                   is_selected(priv->flags));
  }
  if (flag_changed(is_expandable(old_flags), is_expandable(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_EXPANDABLE,
                                   is_expandable(priv->flags));
  }
  if (flag_changed(is_expanded(old_flags), is_expanded(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_EXPANDED,
                                   is_expanded(priv->flags));
  }
  if (flag_changed(is_enabled(old_flags), is_enabled(priv->flags))) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_SENSITIVE,
                                   is_enabled(priv->flags));
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_ENABLED,
                                   is_enabled(priv->flags));
  }
  if (flag_changed(old_flags.is_read_only, flags->is_read_only)) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_READ_ONLY,
                                   flags->is_read_only);
  }
  if (flag_changed(old_flags.is_text_field, flags->is_text_field)) {
    atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_EDITABLE,
                                   flags->is_text_field);
  }
}

// Implements FlAccessibleNode::set_actions.
static void fl_accessible_node_set_actions_impl(FlAccessibleNode* self,
                                                FlutterSemanticsAction actions,
                                                GPtrArray* custom_actions) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);

  // NOTE(robert-ancell): It appears that AtkAction doesn't have a method of
  // notifying that actions have changed, and even if it did an ATK client
  // might access the old IDs before checking for new ones. Keep an eye
  // out for a case where Flutter changes the actions on an item and see
  // if we can resolve this in another way.
  g_ptr_array_remove_range(priv->actions, 0, priv->actions->len);
  for (int i = 0; action_mapping[i].name != nullptr; i++) {
    if (has_action(actions, action_mapping[i].action)) {
      g_ptr_array_add(priv->actions, &action_mapping[i]);
    }
  }

  g_ptr_array_remove_range(priv->custom_actions, 0, priv->custom_actions->len);
  for (guint i = 0; custom_actions != nullptr && i < custom_actions->len; i++) {
    const FlutterSemanticsCustomAction2* action =
        static_cast<const FlutterSemanticsCustomAction2*>(
            g_ptr_array_index(custom_actions, i));
    FlutterSemanticsCustomAction2* copy =
        g_new0(FlutterSemanticsCustomAction2, 1);
    copy->struct_size = sizeof(FlutterSemanticsCustomAction2);
    copy->id = action->id;
    copy->override_action = action->override_action;
    copy->label = g_strdup(action->label != nullptr ? action->label : "");
    copy->hint = g_strdup(action->hint);
    g_ptr_array_add(priv->custom_actions, copy);
  }
}

// Implements FlAccessibleNode::set_value.
static void fl_accessible_node_set_value_impl(FlAccessibleNode* self,
                                              const gchar* value) {}

// Implements FlAccessibleNode::set_text_selection.
static void fl_accessible_node_set_text_selection_impl(FlAccessibleNode* self,
                                                       gint base,
                                                       gint extent) {}

// Implements FlAccessibleNode::set_text_direction.
static void fl_accessible_node_set_text_direction_impl(
    FlAccessibleNode* self,
    FlutterTextDirection direction) {}

// Implements FlAccessibleNode::perform_action.
static void fl_accessible_node_perform_action_impl(
    FlAccessibleNode* self,
    FlutterSemanticsAction action,
    GBytes* data) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  g_autoptr(FlEngine) engine = FL_ENGINE(g_weak_ref_get(&priv->engine));
  if (engine == nullptr) {
    return;
  }
  fl_engine_dispatch_semantics_action(engine, priv->view_id, priv->node_id,
                                      action, data);
}

static void fl_accessible_node_class_init(FlAccessibleNodeClass* klass) {
  G_OBJECT_CLASS(klass)->set_property = fl_accessible_node_set_property;
  G_OBJECT_CLASS(klass)->dispose = fl_accessible_node_dispose;
  ATK_OBJECT_CLASS(klass)->get_name = fl_accessible_node_get_name;
  ATK_OBJECT_CLASS(klass)->get_parent = fl_accessible_node_get_parent;
  ATK_OBJECT_CLASS(klass)->get_index_in_parent =
      fl_accessible_node_get_index_in_parent;
  ATK_OBJECT_CLASS(klass)->get_n_children = fl_accessible_node_get_n_children;
  ATK_OBJECT_CLASS(klass)->ref_child = fl_accessible_node_ref_child;
  ATK_OBJECT_CLASS(klass)->get_role = fl_accessible_node_get_role;
  ATK_OBJECT_CLASS(klass)->ref_state_set = fl_accessible_node_ref_state_set;
  ATK_OBJECT_CLASS(klass)->get_attributes = fl_accessible_node_get_attributes;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_name = fl_accessible_node_set_name_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_extents =
      fl_accessible_node_set_extents_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_flags =
      fl_accessible_node_set_flags_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_actions =
      fl_accessible_node_set_actions_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_value =
      fl_accessible_node_set_value_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_text_selection =
      fl_accessible_node_set_text_selection_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_text_direction =
      fl_accessible_node_set_text_direction_impl;
  FL_ACCESSIBLE_NODE_CLASS(klass)->perform_action =
      fl_accessible_node_perform_action_impl;

  g_object_class_install_property(
      G_OBJECT_CLASS(klass), PROP_ENGINE,
      g_param_spec_object(
          "engine", "engine", "Flutter engine", fl_engine_get_type(),
          static_cast<GParamFlags>(G_PARAM_WRITABLE | G_PARAM_CONSTRUCT_ONLY |
                                   G_PARAM_STATIC_STRINGS)));
  g_object_class_install_property(
      G_OBJECT_CLASS(klass), PROP_VIEW_ID,
      g_param_spec_int64(
          "view-id", "view-id", "View ID that this node belongs to", 0,
          G_MAXINT64, 0,
          static_cast<GParamFlags>(G_PARAM_WRITABLE | G_PARAM_CONSTRUCT_ONLY)));
  g_object_class_install_property(
      G_OBJECT_CLASS(klass), PROP_ID,
      g_param_spec_int(
          "node-id", "node-id", "Accessibility node ID", 0, G_MAXINT, 0,
          static_cast<GParamFlags>(G_PARAM_WRITABLE | G_PARAM_CONSTRUCT_ONLY |
                                   G_PARAM_STATIC_STRINGS)));
}

// Implements AtkImage::get_image_description.
static const gchar* fl_accessible_node_get_image_description(AtkImage* image) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(image);
  return priv->name;
}

// Implements AtkImage::get_image_size.
static void fl_accessible_node_get_image_size(AtkImage* image,
                                              gint* width,
                                              gint* height) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(image);
  *width = priv->width;
  *height = priv->height;
}

// Implements AtkImage::get_image_position.
static void fl_accessible_node_get_image_position(AtkImage* image,
                                                  gint* x,
                                                  gint* y,
                                                  AtkCoordType coord_type) {
  atk_component_get_extents(ATK_COMPONENT(image), x, y, nullptr, nullptr,
                            coord_type);
}

static void fl_accessible_node_image_interface_init(AtkImageIface* iface) {
  iface->get_image_description = fl_accessible_node_get_image_description;
  iface->get_image_size = fl_accessible_node_get_image_size;
  iface->get_image_position = fl_accessible_node_get_image_position;
}

static void fl_accessible_node_component_interface_init(
    AtkComponentIface* iface) {
  iface->get_extents = fl_accessible_node_get_extents;
  iface->get_layer = fl_accessible_node_get_layer;
  iface->ref_accessible_at_point = fl_accessible_node_ref_accessible_at_point;
}

static void fl_accessible_node_action_interface_init(AtkActionIface* iface) {
  iface->do_action = fl_accessible_node_do_action;
  iface->get_n_actions = fl_accessible_node_get_n_actions;
  iface->get_description = fl_accessible_node_get_description;
  iface->get_name = fl_accessible_node_get_name;
}

// Returns the number of UTF-8 characters in this node's text content. A
// Flutter semantics node's text content is its accessibility name.
static gint fl_accessible_node_get_text_length(FlAccessibleNodePrivate* priv) {
  return priv->name != nullptr
             ? static_cast<gint>(g_utf8_strlen(priv->name, -1))
             : 0;
}

// Implements AtkText::get_character_count.
static gint fl_accessible_node_get_character_count(AtkText* text) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(text);
  return fl_accessible_node_get_text_length(priv);
}

// Implements AtkText::get_text.
static gchar* fl_accessible_node_get_text(AtkText* text,
                                          gint start_offset,
                                          gint end_offset) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(text);
  if (priv->name == nullptr) {
    return g_strdup("");
  }

  gint count = fl_accessible_node_get_text_length(priv);
  start_offset = CLAMP(start_offset, 0, count);
  if (end_offset < 0) {
    end_offset = count;
  }
  end_offset = CLAMP(end_offset, start_offset, count);

  return g_utf8_substring(priv->name, start_offset, end_offset);
}

// Implements AtkText::get_character_at_offset.
static gunichar fl_accessible_node_get_character_at_offset(AtkText* text,
                                                           gint offset) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(text);
  if (priv->name == nullptr || offset < 0 ||
      offset >= fl_accessible_node_get_text_length(priv)) {
    return 0;
  }

  return g_utf8_get_char(g_utf8_offset_to_pointer(priv->name, offset));
}

// Implements AtkText::get_caret_offset.
// Static text such as a heading has no caret.
static gint fl_accessible_node_get_caret_offset(AtkText* text) {
  (void)text;
  return -1;
}

// Implements AtkText::get_n_selections.
// Static text such as a heading cannot be selected, so report no selections.
static gint fl_accessible_node_get_n_selections(AtkText* text) {
  (void)text;
  return 0;
}

// Implements AtkText::get_selection.
static gchar* fl_accessible_node_get_selection(AtkText* text,
                                               gint selection_num,
                                               gint* start_offset,
                                               gint* end_offset) {
  (void)text;
  (void)selection_num;
  if (start_offset != nullptr) {
    *start_offset = 0;
  }
  if (end_offset != nullptr) {
    *end_offset = 0;
  }
  return nullptr;
}

// Implements AtkText::get_string_at_offset.
static gchar* fl_accessible_node_get_string_at_offset(
    AtkText* text,
    gint offset,
    AtkTextGranularity granularity,
    gint* start_offset,
    gint* end_offset) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(text);
  gint count = fl_accessible_node_get_text_length(priv);
  if (offset < 0 || offset >= count) {
    if (start_offset != nullptr) {
      *start_offset = 0;
    }
    if (end_offset != nullptr) {
      *end_offset = 0;
    }
    return nullptr;
  }

  switch (granularity) {
    case ATK_TEXT_GRANULARITY_CHAR:
      if (start_offset != nullptr) {
        *start_offset = offset;
      }
      if (end_offset != nullptr) {
        *end_offset = offset + 1;
      }
      return g_utf8_substring(priv->name, offset, offset + 1);
    case ATK_TEXT_GRANULARITY_WORD:
    case ATK_TEXT_GRANULARITY_SENTENCE:
    case ATK_TEXT_GRANULARITY_LINE:
    case ATK_TEXT_GRANULARITY_PARAGRAPH:
      if (start_offset != nullptr) {
        *start_offset = 0;
      }
      if (end_offset != nullptr) {
        *end_offset = count;
      }
      return g_strdup(priv->name != nullptr ? priv->name : "");
    default:
      return nullptr;
  }
}

// Implements AtkText::get_text_at_offset (deprecated, but still used by some
// ATK clients to read the text content of non-editable objects such as
// headings).
static gchar* fl_accessible_node_get_text_at_offset(
    AtkText* text,
    gint offset,
    AtkTextBoundary boundary_type,
    gint* start_offset,
    gint* end_offset) {
  switch (boundary_type) {
    case ATK_TEXT_BOUNDARY_CHAR:
      return fl_accessible_node_get_string_at_offset(
          text, offset, ATK_TEXT_GRANULARITY_CHAR, start_offset, end_offset);
    case ATK_TEXT_BOUNDARY_WORD_START:
    case ATK_TEXT_BOUNDARY_WORD_END:
      return fl_accessible_node_get_string_at_offset(
          text, offset, ATK_TEXT_GRANULARITY_WORD, start_offset, end_offset);
    case ATK_TEXT_BOUNDARY_SENTENCE_START:
    case ATK_TEXT_BOUNDARY_SENTENCE_END:
      return fl_accessible_node_get_string_at_offset(
          text, offset, ATK_TEXT_GRANULARITY_SENTENCE, start_offset,
          end_offset);
    case ATK_TEXT_BOUNDARY_LINE_START:
    case ATK_TEXT_BOUNDARY_LINE_END:
      return fl_accessible_node_get_string_at_offset(
          text, offset, ATK_TEXT_GRANULARITY_LINE, start_offset, end_offset);
    default:
      return nullptr;
  }
}

static void fl_accessible_node_text_interface_init(AtkTextIface* iface) {
  iface->get_character_count = fl_accessible_node_get_character_count;
  iface->get_text = fl_accessible_node_get_text;
  iface->get_character_at_offset = fl_accessible_node_get_character_at_offset;
  iface->get_caret_offset = fl_accessible_node_get_caret_offset;
  iface->get_n_selections = fl_accessible_node_get_n_selections;
  iface->get_selection = fl_accessible_node_get_selection;
  iface->get_text_at_offset = fl_accessible_node_get_text_at_offset;
  iface->get_string_at_offset = fl_accessible_node_get_string_at_offset;
}

static void fl_accessible_node_init(FlAccessibleNode* self) {
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  g_weak_ref_init(&priv->engine, nullptr);
  g_weak_ref_init(&priv->parent, nullptr);
  priv->actions = g_ptr_array_new();
  priv->custom_actions = g_ptr_array_new_with_free_func(
      reinterpret_cast<GDestroyNotify>(custom_action_free));
  priv->children = g_ptr_array_new_with_free_func(g_object_unref);
  priv->children_in_hit_test_order =
      g_ptr_array_new_with_free_func(g_object_unref);
}

FlAccessibleNode* fl_accessible_node_new(FlEngine* engine,
                                         FlutterViewId view_id,
                                         int32_t node_id) {
  FlAccessibleNode* self = FL_ACCESSIBLE_NODE(
      g_object_new(fl_accessible_node_get_type(), "engine", engine, "view-id",
                   view_id, "node-id", node_id, nullptr));
  return self;
}

void fl_accessible_node_set_parent(FlAccessibleNode* self,
                                   AtkObject* parent,
                                   gint index) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  g_weak_ref_set(&priv->parent, parent);
  priv->index = index;
}

void fl_accessible_node_set_children_in_hit_test_order(FlAccessibleNode* self,
                                                       GPtrArray* children) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);

  g_ptr_array_set_size(priv->children_in_hit_test_order, 0);
  for (guint i = 0; i < children->len; i++) {
    g_ptr_array_add(priv->children_in_hit_test_order,
                    g_object_ref(g_ptr_array_index(children, i)));
  }
}

void fl_accessible_node_set_children(FlAccessibleNode* self,
                                     GPtrArray* children) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));
  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);

  // Remove nodes that are no longer required.
  for (guint i = 0; i < priv->children->len;) {
    AtkObject* object = ATK_OBJECT(g_ptr_array_index(priv->children, i));
    if (has_child(children, object)) {
      i++;
    } else {
      g_signal_emit_by_name(self, "children-changed::remove", i, object,
                            nullptr);
      g_ptr_array_remove_index(priv->children, i);
    }
  }

  // Add new nodes and move existing nodes so the order matches.
  for (guint i = 0; i < children->len; i++) {
    AtkObject* object = ATK_OBJECT(g_ptr_array_index(children, i));
    if (i < priv->children->len &&
        g_ptr_array_index(priv->children, i) == object) {
      continue;
    }

    g_object_ref(object);
    guint old_index;
    if (g_ptr_array_find(priv->children, object, &old_index)) {
      g_signal_emit_by_name(self, "children-changed::remove", old_index, object,
                            nullptr);
      g_ptr_array_remove_index(priv->children, old_index);
    }
    g_ptr_array_insert(priv->children, i, object);
    g_signal_emit_by_name(self, "children-changed::add", i, object, nullptr);
  }
}

void fl_accessible_node_set_name(FlAccessibleNode* self, const gchar* name) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_name(self, name);
}

void fl_accessible_node_set_extents(FlAccessibleNode* self,
                                    gint x,
                                    gint y,
                                    gint width,
                                    gint height) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_extents(self, x, y, width,
                                                         height);
}

void fl_accessible_node_set_flags(FlAccessibleNode* self,
                                  FlutterSemanticsFlags* flags) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_flags(self, flags);
}

void fl_accessible_node_set_actions(FlAccessibleNode* self,
                                    FlutterSemanticsAction actions,
                                    GPtrArray* custom_actions) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_actions(self, actions,
                                                         custom_actions);
}

void fl_accessible_node_set_value(FlAccessibleNode* self, const gchar* value) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_value(self, value);
}

void fl_accessible_node_set_text_selection(FlAccessibleNode* self,
                                           gint base,
                                           gint extent) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_text_selection(self, base,
                                                                extent);
}

void fl_accessible_node_set_text_direction(FlAccessibleNode* self,
                                           FlutterTextDirection direction) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->set_text_direction(self,
                                                                direction);
}

void fl_accessible_node_set_heading_level(FlAccessibleNode* self,
                                          int32_t heading_level) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  priv->heading_level = heading_level;
}

void fl_accessible_node_set_identifier(FlAccessibleNode* self,
                                       const gchar* identifier) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  g_free(priv->identifier);
  priv->identifier = g_strdup(identifier);
}

void fl_accessible_node_set_defunct(FlAccessibleNode* self) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  FlAccessibleNodePrivate* priv = FL_ACCESSIBLE_NODE_GET_PRIVATE(self);
  if (priv->defunct) {
    return;
  }
  priv->defunct = TRUE;
  atk_object_notify_state_change(ATK_OBJECT(self), ATK_STATE_DEFUNCT, TRUE);
}

void fl_accessible_node_perform_action(FlAccessibleNode* self,
                                       FlutterSemanticsAction action,
                                       GBytes* data) {
  g_return_if_fail(FL_IS_ACCESSIBLE_NODE(self));

  return FL_ACCESSIBLE_NODE_GET_CLASS(self)->perform_action(self, action, data);
}
