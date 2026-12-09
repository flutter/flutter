// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/wayland/wayland_window.h"

#include <memory>

#include "flutter/shell/platform/linux_next/event_loop.h"
#include "flutter/shell/platform/linux_next/testing/fake_wayland_compositor.h"
#include "flutter/shell/platform/linux_next/wayland/wayland_display.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"

namespace flutter::testing {

namespace {

class TestDelegate : public Window::Delegate {
 public:
  void OnWindowConfigure() override { configure_count++; }
  void OnWindowClose() override { close_count++; }

  int configure_count = 0;
  int close_count = 0;
};

class WaylandWindowTest : public ::testing::Test {
 protected:
  void SetUp() override {
    FlutterLinuxResult result;
    display_ = WaylandDisplay::Create(&event_loop_, &result);
    ASSERT_EQ(result, kFlutterLinuxResultSuccess);
  }

  void TearDown() override {
    window_.reset();
    display_.reset();
  }

  void CreateWindow(const Window::Params& params) {
    window_ = display_->CreateWindow(&delegate_, params);
    ASSERT_NE(window_, nullptr);
  }

  // Processes the events sent by the compositor, and has the compositor
  // process the requests made in response.
  void Roundtrip() {
    ASSERT_GE(wl_display_roundtrip(display_->display()), 0);
    ASSERT_GE(wl_display_roundtrip(display_->display()), 0);
  }

  // Adds globals for the viewporter, and the fractional scale manager if
  // |fractional_scale| is true.
  void AddScalingGlobals(bool fractional_scale) {
    compositor_.AddGlobal(&wp_viewporter_interface, 1);
    if (fractional_scale) {
      compositor_.AddGlobal(&wp_fractional_scale_manager_v1_interface, 1);
    }
    Roundtrip();
  }

  // Adds an output with |scale|, and returns the client's object for it.
  wl_resource* AddOutput(int32_t scale, wl_global** global = nullptr) {
    wl_global* output_global = compositor_.AddGlobal(&wl_output_interface, 3);
    if (global != nullptr) {
      *global = output_global;
    }
    Roundtrip();
    wl_resource* output = compositor_.GetObject("wl_output");
    SetOutputScale(output, scale);
    return output;
  }

  void SetOutputScale(wl_resource* output, int32_t scale) {
    compositor_.SendEvent(output, "scale", {IntArgument(scale)});
    compositor_.SendEvent(output, "done");
    Roundtrip();
  }

  void SendSurfaceEvent(const std::string& event, wl_resource* output) {
    compositor_.SendEvent(compositor_.GetObject("wl_surface"), event,
                          {ObjectArgument(output)});
    Roundtrip();
  }

  FakeWaylandCompositor compositor_;
  EventLoop event_loop_;
  std::unique_ptr<WaylandDisplay> display_;
  TestDelegate delegate_;
  std::unique_ptr<Window> window_;
};

}  // namespace

TEST_F(WaylandWindowTest, UsesInitialSizeIfCompositorDoesNotChoose) {
  CreateWindow({.width = 800, .height = 600});
  EXPECT_EQ(window_->width(), 800);
  EXPECT_EQ(window_->height(), 600);
  EXPECT_EQ(delegate_.configure_count, 1);
}

TEST_F(WaylandWindowTest, InvalidInitialSize) {
  CreateWindow({.width = 0, .height = -1});
  EXPECT_EQ(window_->width(), 1);
  EXPECT_EQ(window_->height(), 1);
}

TEST_F(WaylandWindowTest, Resize) {
  CreateWindow({.width = 800, .height = 600});
  uint32_t serial = compositor_.ConfigureToplevel(
      compositor_.GetObject("xdg_toplevel"), 1024, 768);
  Roundtrip();
  EXPECT_EQ(window_->width(), 1024);
  EXPECT_EQ(window_->height(), 768);
  EXPECT_EQ(delegate_.configure_count, 2);
  EXPECT_EQ(compositor_.GetRequests("xdg_surface").back(),
            "ack_configure(" + std::to_string(serial) + ")");
}

TEST_F(WaylandWindowTest, ConfigureWithSameSize) {
  CreateWindow({.width = 800, .height = 600});
  compositor_.ConfigureToplevel(compositor_.GetObject("xdg_toplevel"), 800,
                                600);
  Roundtrip();
  EXPECT_EQ(delegate_.configure_count, 1);
}

TEST_F(WaylandWindowTest, ConfigureWithoutSize) {
  CreateWindow({.width = 800, .height = 600});
  compositor_.ConfigureToplevel(compositor_.GetObject("xdg_toplevel"), 0, 0);
  Roundtrip();
  EXPECT_EQ(window_->width(), 800);
  EXPECT_EQ(window_->height(), 600);
  EXPECT_EQ(delegate_.configure_count, 1);
}

TEST_F(WaylandWindowTest, Close) {
  CreateWindow({.width = 800, .height = 600});
  compositor_.SendEvent(compositor_.GetObject("xdg_toplevel"), "close");
  Roundtrip();
  EXPECT_EQ(delegate_.close_count, 1);
}

TEST_F(WaylandWindowTest, ApplicationIdAndTitle) {
  CreateWindow(
      {.width = 800, .height = 600, .application_id = "com.example.test"});
  window_->SetTitle("Hello");
  Roundtrip();
  EXPECT_THAT(compositor_.GetRequests("xdg_toplevel"),
              ::testing::ElementsAre("set_app_id(\"com.example.test\")",
                                     "set_title(\"Hello\")"));
}

TEST_F(WaylandWindowTest, ContentIsFlipped) {
  CreateWindow({.width = 800, .height = 600});
  EXPECT_THAT(compositor_.GetRequests("wl_surface"),
              ::testing::Contains(
                  "set_buffer_transform(" +
                  std::to_string(WL_OUTPUT_TRANSFORM_FLIPPED_180) + ")"));
}

TEST_F(WaylandWindowTest, DestroysObjects) {
  CreateWindow({.width = 800, .height = 600});
  window_.reset();
  Roundtrip();
  EXPECT_THAT(compositor_.GetObjects("wl_surface"), ::testing::IsEmpty());
  EXPECT_THAT(compositor_.GetObjects("xdg_surface"), ::testing::IsEmpty());
  EXPECT_THAT(compositor_.GetObjects("xdg_toplevel"), ::testing::IsEmpty());
}

TEST_F(WaylandWindowTest, FractionalScale) {
  AddScalingGlobals(true);
  CreateWindow({.width = 800, .height = 600});
  EXPECT_EQ(window_->scale(), 1.0);

  // Scales are in 120ths.
  compositor_.SendEvent(compositor_.GetObject("wp_fractional_scale_v1"),
                        "preferred_scale", {UintArgument(180)});
  Roundtrip();
  EXPECT_EQ(window_->scale(), 1.5);
  EXPECT_EQ(window_->physical_width(), 1200);
  EXPECT_EQ(window_->physical_height(), 900);
  EXPECT_EQ(delegate_.configure_count, 2);
}

TEST_F(WaylandWindowTest, FractionalScaleIgnoresIntegerScales) {
  AddScalingGlobals(true);
  wl_resource* output = AddOutput(3);
  CreateWindow({.width = 800, .height = 600});
  compositor_.SendEvent(compositor_.GetObject("wl_surface"),
                        "preferred_buffer_scale", {IntArgument(2)});
  SendSurfaceEvent("enter", output);
  EXPECT_EQ(window_->scale(), 1.0);
}

TEST_F(WaylandWindowTest, PreferredBufferScale) {
  AddScalingGlobals(false);
  wl_resource* output = AddOutput(3);
  CreateWindow({.width = 800, .height = 600});
  SendSurfaceEvent("enter", output);
  EXPECT_EQ(window_->scale(), 3.0);

  // The scale the compositor prefers is used over the output scale.
  compositor_.SendEvent(compositor_.GetObject("wl_surface"),
                        "preferred_buffer_scale", {IntArgument(2)});
  Roundtrip();
  EXPECT_EQ(window_->scale(), 2.0);
  EXPECT_EQ(window_->physical_width(), 1600);
  EXPECT_EQ(delegate_.configure_count, 3);
}

TEST_F(WaylandWindowTest, OutputScale) {
  AddScalingGlobals(false);
  wl_resource* output1 = AddOutput(1);
  wl_resource* output2 = AddOutput(3);
  CreateWindow({.width = 800, .height = 600});

  SendSurfaceEvent("enter", output1);
  EXPECT_EQ(window_->scale(), 1.0);

  // The highest scale of the outputs is used.
  SendSurfaceEvent("enter", output2);
  EXPECT_EQ(window_->scale(), 3.0);
  EXPECT_EQ(delegate_.configure_count, 2);

  SendSurfaceEvent("leave", output2);
  EXPECT_EQ(window_->scale(), 1.0);
  EXPECT_EQ(delegate_.configure_count, 3);
}

TEST_F(WaylandWindowTest, OutputScaleChanged) {
  AddScalingGlobals(false);
  wl_resource* output = AddOutput(1);
  CreateWindow({.width = 800, .height = 600});
  SendSurfaceEvent("enter", output);

  SetOutputScale(output, 2);
  EXPECT_EQ(window_->scale(), 2.0);
  EXPECT_EQ(delegate_.configure_count, 2);
}

TEST_F(WaylandWindowTest, OutputRemoved) {
  AddScalingGlobals(false);
  wl_resource* output1 = AddOutput(1);
  wl_global* global2;
  wl_resource* output2 = AddOutput(2, &global2);
  CreateWindow({.width = 800, .height = 600});
  SendSurfaceEvent("enter", output1);
  SendSurfaceEvent("enter", output2);
  EXPECT_EQ(window_->scale(), 2.0);

  compositor_.RemoveGlobal(global2);
  Roundtrip();
  EXPECT_EQ(window_->scale(), 1.0);
}

TEST_F(WaylandWindowTest, NoScalingWithoutViewporter) {
  wl_resource* output = AddOutput(2);
  CreateWindow({.width = 800, .height = 600});
  SendSurfaceEvent("enter", output);
  compositor_.SendEvent(compositor_.GetObject("wl_surface"),
                        "preferred_buffer_scale", {IntArgument(2)});
  Roundtrip();
  EXPECT_EQ(window_->scale(), 1.0);
  EXPECT_THAT(compositor_.GetObjects("wp_viewport"), ::testing::IsEmpty());
}

}  // namespace flutter::testing
