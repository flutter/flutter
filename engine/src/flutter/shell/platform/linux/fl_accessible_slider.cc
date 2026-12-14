// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_accessible_slider.h"

#include <cmath>

// The most increase or decrease actions sent to set a value.
static constexpr int kMaxValueSteps = 100;

struct _FlAccessibleSlider {
  FlAccessibleNode parent_instance;

  FlutterSemanticsAction actions;
  gchar* value;
  gchar* min_value;
  gchar* max_value;

  // The value being set by repeatedly increasing or decreasing it.
  gboolean has_target_value;
  gdouble target_value;
  int remaining_steps;
};

static void fl_accessible_value_iface_init(AtkValueIface* iface);

G_DEFINE_TYPE_WITH_CODE(FlAccessibleSlider,
                        fl_accessible_slider,
                        fl_accessible_node_get_type(),
                        G_IMPLEMENT_INTERFACE(ATK_TYPE_VALUE,
                                              fl_accessible_value_iface_init))

// Parses a value such as "50%" or "3.5". Flutter only provides the value as
// text, so this is a percentage or a plain number for most sliders.
static gboolean parse_value(const gchar* value,
                            gdouble* number,
                            gboolean* percent) {
  *number = 0;
  *percent = FALSE;
  if (value == nullptr || value[0] == '\0') {
    return FALSE;
  }
  gchar* end = nullptr;
  *number = g_ascii_strtod(value, &end);
  if (end == value) {
    return FALSE;
  }
  while (*end == ' ') {
    end++;
  }
  *percent = *end == '%';
  if (*percent) {
    end++;
  }
  return *end == '\0' && std::isfinite(*number);
}

// Gets the current value and range of the slider. Returns FALSE if the value
// isn't numeric.
static gboolean get_value(FlAccessibleSlider* self,
                          gdouble* value,
                          gboolean* has_minimum,
                          gdouble* minimum,
                          gboolean* has_maximum,
                          gdouble* maximum) {
  gboolean value_percent;
  gboolean has_value = parse_value(self->value, value, &value_percent);

  gboolean min_percent, max_percent;
  *has_minimum = parse_value(self->min_value, minimum, &min_percent);
  *has_maximum = parse_value(self->max_value, maximum, &max_percent);

  if (!has_value || min_percent || max_percent) {
    *value = *minimum = *maximum = 0;
    *has_minimum = *has_maximum = FALSE;
    return FALSE;
  }

  if (value_percent && *has_minimum && *has_maximum) {
    *value = *minimum + *value / 100 * (*maximum - *minimum);
  }
  return TRUE;
}

static void step_value(FlAccessibleSlider* self, gboolean increase) {
  FlutterSemanticsAction action = increase ? kFlutterSemanticsActionIncrease
                                           : kFlutterSemanticsActionDecrease;
  if ((self->actions & action) == 0) {
    self->has_target_value = FALSE;
    return;
  }
  fl_accessible_node_perform_action(FL_ACCESSIBLE_NODE(self), action, nullptr);
}

static void fl_accessible_slider_dispose(GObject* object) {
  FlAccessibleSlider* self = FL_ACCESSIBLE_SLIDER(object);

  g_clear_pointer(&self->value, g_free);
  g_clear_pointer(&self->min_value, g_free);
  g_clear_pointer(&self->max_value, g_free);

  G_OBJECT_CLASS(fl_accessible_slider_parent_class)->dispose(object);
}

// Overrides FlAccessibleNode::set_actions.
static void fl_accessible_slider_set_actions(FlAccessibleNode* node,
                                             FlutterSemanticsAction actions) {
  FlAccessibleSlider* self = FL_ACCESSIBLE_SLIDER(node);
  self->actions = actions;
  FL_ACCESSIBLE_NODE_CLASS(fl_accessible_slider_parent_class)
      ->set_actions(node, actions);
}

// Implements FlAccessibleNode::set_value_and_range.
static void fl_accessible_slider_set_value_and_range(FlAccessibleNode* node,
                                                     const gchar* value,
                                                     const gchar* min_value,
                                                     const gchar* max_value) {
  FlAccessibleSlider* self = FL_ACCESSIBLE_SLIDER(node);

  const gboolean value_changed = g_strcmp0(self->value, value) != 0;
  const gboolean min_value_changed = g_strcmp0(self->min_value, min_value) != 0;
  const gboolean max_value_changed = g_strcmp0(self->max_value, max_value) != 0;
  if (!value_changed && !min_value_changed && !max_value_changed) {
    return;
  }

  gdouble old_value, old_minimum, old_maximum;
  gboolean had_minimum, had_maximum;
  gboolean had_value = get_value(self, &old_value, &had_minimum, &old_minimum,
                                 &had_maximum, &old_maximum);

  if (value_changed) {
    g_free(self->value);
    self->value = g_strdup(value);
  }
  if (min_value_changed) {
    g_free(self->min_value);
    self->min_value = g_strdup(min_value);
  }
  if (max_value_changed) {
    g_free(self->max_value);
    self->max_value = g_strdup(max_value);
  }

  gdouble new_value, new_minimum, new_maximum;
  gboolean has_minimum, has_maximum;
  gboolean has_value = get_value(self, &new_value, &has_minimum, &new_minimum,
                                 &has_maximum, &new_maximum);
  g_signal_emit_by_name(self, "value-changed", new_value, self->value);
  g_object_notify(G_OBJECT(self), "accessible-value");

  if (!value_changed || !has_value || !self->has_target_value) {
    return;
  }

  // Keep stepping until the target is reached, or the value stops moving.
  if (!had_value || !has_value || new_value == old_value ||
      --self->remaining_steps <= 0) {
    self->has_target_value = FALSE;
    return;
  }
  gboolean increasing = new_value > old_value;
  if (increasing ? new_value >= self->target_value
                 : new_value <= self->target_value) {
    self->has_target_value = FALSE;
    return;
  }
  step_value(self, increasing);
}

// Implements AtkValue::get_value_and_text.
static void fl_accessible_slider_get_value_and_text(AtkValue* value,
                                                    gdouble* current_value,
                                                    gchar** text) {
  FlAccessibleSlider* self = FL_ACCESSIBLE_SLIDER(value);
  gdouble minimum, maximum;
  gboolean has_minimum, has_maximum;
  get_value(self, current_value, &has_minimum, &minimum, &has_maximum,
            &maximum);
  if (text != nullptr) {
    *text = g_strdup(self->value != nullptr ? self->value : "");
  }
}

// Implements AtkValue::get_range.
static AtkRange* fl_accessible_slider_get_range(AtkValue* value) {
  FlAccessibleSlider* self = FL_ACCESSIBLE_SLIDER(value);
  gdouble current, minimum, maximum;
  gboolean has_minimum, has_maximum;
  get_value(self, &current, &has_minimum, &minimum, &has_maximum, &maximum);
  if (!has_minimum || !has_maximum) {
    return nullptr;
  }
  return atk_range_new(minimum, maximum, nullptr);
}

// Implements AtkValue::set_value.
static void fl_accessible_slider_set_atk_value(AtkValue* value,
                                               gdouble new_value) {
  FlAccessibleSlider* self = FL_ACCESSIBLE_SLIDER(value);

  self->has_target_value = FALSE;
  gdouble current, minimum, maximum;
  gboolean has_minimum, has_maximum;
  if (!get_value(self, &current, &has_minimum, &minimum, &has_maximum,
                 &maximum) ||
      new_value == current) {
    return;
  }

  // Flutter can only step the value, so step until the target is reached.
  self->has_target_value = TRUE;
  self->target_value = new_value;
  self->remaining_steps = kMaxValueSteps;
  step_value(self, new_value > current);
}

static void fl_accessible_slider_class_init(FlAccessibleSliderClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = fl_accessible_slider_dispose;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_actions =
      fl_accessible_slider_set_actions;
  FL_ACCESSIBLE_NODE_CLASS(klass)->set_value_and_range =
      fl_accessible_slider_set_value_and_range;
}

static void fl_accessible_value_iface_init(AtkValueIface* iface) {
  iface->get_value_and_text = fl_accessible_slider_get_value_and_text;
  iface->get_range = fl_accessible_slider_get_range;
  iface->set_value = fl_accessible_slider_set_atk_value;
}

static void fl_accessible_slider_init(FlAccessibleSlider* self) {}

FlAccessibleNode* fl_accessible_slider_new(FlEngine* engine,
                                           FlutterViewId view_id,
                                           int32_t id) {
  return FL_ACCESSIBLE_NODE(g_object_new(fl_accessible_slider_get_type(),
                                         "engine", engine, "view-id", view_id,
                                         "node-id", id, nullptr));
}
