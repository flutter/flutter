// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <memory>
#include <type_traits>
#include <vector>

#include "flutter/impeller/renderer/backend/gles/gles.h"
#include "flutter/shell/platform/windows/compositor_opengl.h"
#include "flutter/shell/platform/windows/egl/manager.h"
#include "flutter/shell/platform/windows/flutter_windows_view.h"
#include "flutter/shell/platform/windows/testing/egl/mock_context.h"
#include "flutter/shell/platform/windows/testing/egl/mock_manager.h"
#include "flutter/shell/platform/windows/testing/egl/mock_window_surface.h"
#include "flutter/shell/platform/windows/testing/engine_modifier.h"
#include "flutter/shell/platform/windows/testing/flutter_windows_engine_builder.h"
#include "flutter/shell/platform/windows/testing/mock_window_binding_handler.h"
#include "flutter/shell/platform/windows/testing/view_modifier.h"
#include "flutter/shell/platform/windows/testing/windows_test.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

namespace {
using ::testing::AnyNumber;
using ::testing::Return;

void MockGetIntegerv(GLenum name, int* value) {
  if (name == GL_NUM_EXTENSIONS) {
    *value = 1;
  } else {
    *value = 0;
  }
}

const unsigned char* MockGetString(GLenum name) {
  switch (name) {
    case GL_VERSION:
    case GL_SHADING_LANGUAGE_VERSION:
      return reinterpret_cast<const unsigned char*>("3.0");
    default:
      return reinterpret_cast<const unsigned char*>("");
  }
}

const unsigned char* MockGetStringi(GLenum name, int index) {
  if (name == GL_EXTENSIONS) {
    return reinterpret_cast<const unsigned char*>("GL_ANGLE_framebuffer_blit");
  } else {
    return reinterpret_cast<const unsigned char*>("");
  }
}

GLenum MockGetError() {
  return GL_NO_ERROR;
}

void MockGetIntegervWithMSAA(GLenum name, int* value) {
  if (name == GL_NUM_EXTENSIONS) {
    *value = 2;
  } else {
    *value = 0;
  }
}

const unsigned char* MockGetStringiWithMSAA(GLenum name, int index) {
  static constexpr const char* extensions[] = {
      "GL_ANGLE_framebuffer_blit", "GL_EXT_multisampled_render_to_texture"};
  if (name == GL_EXTENSIONS && index < 2) {
    return reinterpret_cast<const unsigned char*>(extensions[index]);
  }
  return reinterpret_cast<const unsigned char*>("");
}

void DoNothing() {}

template <typename T, typename U>
struct CheckSameSignature : std::false_type {};

template <typename Ret, typename... Args>
struct CheckSameSignature<Ret(Args...), Ret(Args...)> : std::true_type {};

const impeller::ProcTableGLES::Resolver kMockResolver = [](const char* name) {
  std::string function_name{name};

  if (function_name == "glGetString") {
    return reinterpret_cast<void*>(&MockGetString);
  } else if (function_name == "glGetStringi") {
    return reinterpret_cast<void*>(&MockGetStringi);
  } else if (function_name == "glGetIntegerv") {
    return reinterpret_cast<void*>(&MockGetIntegerv);
  } else if (function_name == "glGetError") {
    return reinterpret_cast<void*>(&MockGetError);
  } else {
    return reinterpret_cast<void*>(&DoNothing);
  }
};

const impeller::ProcTableGLES::Resolver kMockResolverWithMSAA =
    [](const char* name) {
      std::string_view function_name{name};

      if (function_name == "glGetStringi") {
        return reinterpret_cast<void*>(&MockGetStringiWithMSAA);
      } else if (function_name == "glGetIntegerv") {
        return reinterpret_cast<void*>(&MockGetIntegervWithMSAA);
      }
      return kMockResolver(name);
    };

void MockGetIntegervWithOffscreenMSAA(GLenum name, int* value) {
  if (name == GL_NUM_EXTENSIONS) {
    *value = 1;
  } else if (name == GL_MAX_SAMPLES) {
    *value = 4;
  } else {
    *value = 0;
  }
}

const unsigned char* MockGetStringWithOffscreenMSAA(GLenum name) {
  switch (name) {
    case GL_VERSION:
      return reinterpret_cast<const unsigned char*>("OpenGL ES 3.0");
    case GL_SHADING_LANGUAGE_VERSION:
      return reinterpret_cast<const unsigned char*>("OpenGL ES GLSL ES 3.0");
    default:
      return reinterpret_cast<const unsigned char*>("");
  }
}

const impeller::ProcTableGLES::Resolver kMockResolverWithOffscreenMSAA =
    [](const char* name) -> void* {
  std::string_view function_name{name};

  if (function_name == "glGetString") {
    return reinterpret_cast<void*>(&MockGetStringWithOffscreenMSAA);
  } else if (function_name == "glGetIntegerv") {
    return reinterpret_cast<void*>(&MockGetIntegervWithOffscreenMSAA);
  }
  return kMockResolver(name);
};

// ANGLE returns these strings for an OpenGL ES 2.0 context
const unsigned char* MockGetStringGLES2(GLenum name) {
  switch (name) {
    case GL_VERSION:
      return reinterpret_cast<const unsigned char*>("OpenGL ES 2.0");
    case GL_SHADING_LANGUAGE_VERSION:
      return reinterpret_cast<const unsigned char*>("OpenGL ES GLSL ES 1.00");
    case GL_EXTENSIONS:
      return reinterpret_cast<const unsigned char*>(
          "GL_ANGLE_framebuffer_blit GL_EXT_texture_format_BGRA8888");
    default:
      return reinterpret_cast<const unsigned char*>("");
  }
}

static_assert(CheckSameSignature<decltype(MockGetStringGLES2),  //
                                 decltype(glGetString)>::value);

const unsigned char* MockGetStringGLES3(GLenum name) {
  switch (name) {
    case GL_VERSION:
      return reinterpret_cast<const unsigned char*>("OpenGL ES 3.0");
    case GL_SHADING_LANGUAGE_VERSION:
      return reinterpret_cast<const unsigned char*>("OpenGL ES GLSL ES 3.00");
    default:
      return reinterpret_cast<const unsigned char*>("");
  }
}

static_assert(CheckSameSignature<decltype(MockGetStringGLES3),  //
                                 decltype(glGetString)>::value);

std::vector<GLint>& TexImage2DInternalFormats() {
  static std::vector<GLint> internal_formats;
  return internal_formats;
}

void RecordTexImage2D(GLenum,
                      GLint,
                      GLint internalformat,
                      GLsizei,
                      GLsizei,
                      GLint,
                      GLenum,
                      GLenum,
                      const void*) {
  TexImage2DInternalFormats().push_back(internalformat);
}

static_assert(CheckSameSignature<decltype(RecordTexImage2D),  //
                                 decltype(glTexImage2D)>::value);

const impeller::ProcTableGLES::Resolver kRecordingResolverGLES2 =
    [](const char* name) -> void* {
  std::string_view function_name{name};
  if (function_name == "glGetString") {
    return reinterpret_cast<void*>(&MockGetStringGLES2);
  } else if (function_name == "glTexImage2D") {
    return reinterpret_cast<void*>(&RecordTexImage2D);
  }
  return kMockResolver(name);
};

const impeller::ProcTableGLES::Resolver kRecordingResolverGLES3 =
    [](const char* name) -> void* {
  std::string_view function_name{name};
  if (function_name == "glGetString") {
    return reinterpret_cast<void*>(&MockGetStringGLES3);
  } else if (function_name == "glTexImage2D") {
    return reinterpret_cast<void*>(&RecordTexImage2D);
  }
  return kMockResolver(name);
};

// Tests the compositor against mocked EGL and OpenGL, unlike
// CompositorOpenGLANGLETest in compositor_opengl_angle_unittests.cc, which uses
// ANGLE.
class CompositorOpenGLTest : public WindowsTest {
 public:
  CompositorOpenGLTest() = default;
  virtual ~CompositorOpenGLTest() = default;

 protected:
  void TearDown() override {
    TexImage2DInternalFormats().clear();
    WindowsTest::TearDown();
  }

  FlutterWindowsEngine* engine() { return engine_.get(); }
  FlutterWindowsView* view() { return view_.get(); }
  egl::MockManager* egl_manager() { return egl_manager_; }
  egl::MockContext* render_context() { return render_context_.get(); }
  egl::MockWindowSurface* surface() { return surface_; }

  void UseHeadlessEngine() {
    auto egl_manager = std::make_unique<egl::MockManager>();
    render_context_ = std::make_unique<egl::MockContext>();
    egl_manager_ = egl_manager.get();

    EXPECT_CALL(*egl_manager_, render_context)
        .Times(AnyNumber())
        .WillRepeatedly(Return(render_context_.get()));

    FlutterWindowsEngineBuilder builder{GetContext()};

    engine_ = builder.Build();
    EngineModifier modifier{engine_.get()};
    modifier.SetEGLManager(std::move(egl_manager));
  }

  void UseEngineWithView(bool add_surface = true) {
    UseHeadlessEngine();

    auto window = std::make_unique<MockWindowBindingHandler>();
    EXPECT_CALL(*window.get(), SetView).Times(1);
    EXPECT_CALL(*window.get(), GetWindowHandle).WillRepeatedly(Return(nullptr));

    view_ = std::make_unique<FlutterWindowsView>(kImplicitViewId, engine_.get(),
                                                 std::move(window), false,
                                                 BoxConstraints());

    if (add_surface) {
      auto surface = std::make_unique<egl::MockWindowSurface>();
      surface_ = surface.get();

      EXPECT_CALL(*surface_, Destroy).Times(AnyNumber());

      ViewModifier modifier{view_.get()};
      modifier.SetSurface(std::move(surface));
    }
  }

 private:
  std::unique_ptr<FlutterWindowsEngine> engine_;
  std::unique_ptr<FlutterWindowsView> view_;
  std::unique_ptr<egl::MockContext> render_context_;
  egl::MockWindowSurface* surface_;
  egl::MockManager* egl_manager_;

  FML_DISALLOW_COPY_AND_ASSIGN(CompositorOpenGLTest);
};

}  // namespace

TEST_F(CompositorOpenGLTest, DirectMSAA4RequiresFramebufferMetadata) {
  UseHeadlessEngine();
  CompositorOpenGL compositor{engine(), kMockResolver,
                              /*enable_impeller=*/true};
  FlutterBackingStore store = {};
  store.type = kFlutterBackingStoreTypeSoftware;
  EXPECT_FALSE(compositor.SupportsDirectMSAA4Rendering(store));

  store.type = kFlutterBackingStoreTypeOpenGL;
  store.open_gl.type = kFlutterOpenGLTargetTypeTexture;
  EXPECT_FALSE(compositor.SupportsDirectMSAA4Rendering(store));

  store.open_gl.type = kFlutterOpenGLTargetTypeFramebuffer;
  store.open_gl.framebuffer = {};
  store.open_gl.framebuffer.name = 1;
  EXPECT_FALSE(compositor.SupportsDirectMSAA4Rendering(store));
}

TEST_F(CompositorOpenGLTest, CreateBackingStore) {
  UseHeadlessEngine();

  auto compositor =
      CompositorOpenGL{engine(), kMockResolver, /*enable_impeller=*/false};

  FlutterBackingStoreConfig config = {};
  FlutterBackingStore backing_store = {};

  EXPECT_CALL(*render_context(), MakeCurrent).WillOnce(Return(true));
  ASSERT_TRUE(compositor.CreateBackingStore(config, &backing_store));
  ASSERT_TRUE(compositor.CollectBackingStore(&backing_store));
}

TEST_F(CompositorOpenGLTest, CreateBackingStoreImpellerNoMSAA) {
  UseHeadlessEngine();

  static int framebuffer_texture2d_calls = 0;
  static int framebuffer_texture2d_multisample_calls = 0;
  framebuffer_texture2d_calls = 0;
  framebuffer_texture2d_multisample_calls = 0;

  const impeller::ProcTableGLES::Resolver resolver =
      [](const char* name) -> void* {
    std::string_view function_name{name};
    if (function_name == "glFramebufferTexture2D") {
      return reinterpret_cast<void*>(
          +[](GLenum, GLenum, GLenum, GLuint, GLint) {
            framebuffer_texture2d_calls++;
          });
    } else if (function_name == "glFramebufferTexture2DMultisampleEXT") {
      return reinterpret_cast<void*>(
          +[](GLenum, GLenum, GLenum, GLuint, GLint, GLsizei) {
            framebuffer_texture2d_multisample_calls++;
          });
    }
    return kMockResolver(name);
  };

  auto compositor =
      CompositorOpenGL{engine(), resolver, /*enable_impeller=*/true};
  FlutterBackingStoreConfig config = {};
  FlutterBackingStore backing_store = {};

  EXPECT_CALL(*render_context(), MakeCurrent).WillOnce(Return(true));
  ASSERT_TRUE(compositor.CreateBackingStore(config, &backing_store));
  EXPECT_EQ(framebuffer_texture2d_calls, 1);
  EXPECT_EQ(framebuffer_texture2d_multisample_calls, 0);
  ASSERT_TRUE(compositor.CollectBackingStore(&backing_store));
}

TEST_F(CompositorOpenGLTest, CreateBackingStoreImpellerMSAA) {
  UseHeadlessEngine();

  static int framebuffer_texture2d_calls = 0;
  static int framebuffer_texture2d_multisample_calls = 0;
  framebuffer_texture2d_calls = 0;
  framebuffer_texture2d_multisample_calls = 0;

  const impeller::ProcTableGLES::Resolver resolver =
      [](const char* name) -> void* {
    std::string_view function_name{name};
    if (function_name == "glFramebufferTexture2D") {
      return reinterpret_cast<void*>(
          +[](GLenum, GLenum, GLenum, GLuint, GLint) {
            framebuffer_texture2d_calls++;
          });
    } else if (function_name == "glFramebufferTexture2DMultisampleEXT") {
      return reinterpret_cast<void*>(
          +[](GLenum, GLenum, GLenum, GLuint, GLint, GLsizei) {
            framebuffer_texture2d_multisample_calls++;
          });
    }
    return kMockResolverWithMSAA(name);
  };

  auto compositor =
      CompositorOpenGL{engine(), resolver, /*enable_impeller=*/true};
  FlutterBackingStoreConfig config = {};
  FlutterBackingStore backing_store = {};

  EXPECT_CALL(*render_context(), MakeCurrent).WillOnce(Return(true));
  ASSERT_TRUE(compositor.CreateBackingStore(config, &backing_store));
  EXPECT_EQ(framebuffer_texture2d_calls, 0);
  EXPECT_EQ(framebuffer_texture2d_multisample_calls, 1);
  ASSERT_TRUE(compositor.CollectBackingStore(&backing_store));
}

// Verifies that when implicit MSAA is unsupported but offscreen MSAA is
// supported (OpenGL ES 3.0+ with GL_MAX_SAMPLES >= 4), CompositorOpenGL
// creates 4x MSAA color and depth/stencil renderbuffers.
TEST_F(CompositorOpenGLTest, CreateBackingStoreImpellerOffscreenMSAA) {
  UseHeadlessEngine();

  static int framebuffer_texture2d_calls = 0;
  static int framebuffer_texture2d_multisample_calls = 0;
  static int renderbuffer_storage_multisample_calls = 0;
  static int renderbuffer_storage_multisample_samples = 0;
  static int framebuffer_renderbuffer_calls = 0;
  static int delete_renderbuffers_calls = 0;
  static int delete_textures_calls = 0;

  framebuffer_texture2d_calls = 0;
  framebuffer_texture2d_multisample_calls = 0;
  renderbuffer_storage_multisample_calls = 0;
  renderbuffer_storage_multisample_samples = 0;
  framebuffer_renderbuffer_calls = 0;
  delete_renderbuffers_calls = 0;
  delete_textures_calls = 0;

  const impeller::ProcTableGLES::Resolver resolver =
      [](const char* name) -> void* {
    std::string_view function_name{name};
    if (function_name == "glFramebufferTexture2D") {
      return reinterpret_cast<void*>(
          +[](GLenum, GLenum, GLenum, GLuint, GLint) {
            framebuffer_texture2d_calls++;
          });
    } else if (function_name == "glFramebufferTexture2DMultisampleEXT") {
      return reinterpret_cast<void*>(
          +[](GLenum, GLenum, GLenum, GLuint, GLint, GLsizei) {
            framebuffer_texture2d_multisample_calls++;
          });
    } else if (function_name == "glGenRenderbuffers") {
      return reinterpret_cast<void*>(+[](GLsizei n, GLuint* renderbuffers) {
        static GLuint next_id = 1;
        for (GLsizei i = 0; i < n; i++) {
          renderbuffers[i] = next_id++;
        }
      });
    } else if (function_name == "glRenderbufferStorageMultisample") {
      return reinterpret_cast<void*>(+[](GLenum target, GLsizei samples,
                                         GLenum internalformat, GLsizei width,
                                         GLsizei height) {
        renderbuffer_storage_multisample_calls++;
        renderbuffer_storage_multisample_samples = samples;
      });
    } else if (function_name == "glFramebufferRenderbuffer") {
      return reinterpret_cast<void*>(+[](GLenum, GLenum, GLenum, GLuint) {
        framebuffer_renderbuffer_calls++;
      });
    } else if (function_name == "glDeleteRenderbuffers") {
      return reinterpret_cast<void*>(
          +[](GLsizei n, const GLuint* renderbuffers) {
            delete_renderbuffers_calls += n;
          });
    } else if (function_name == "glDeleteTextures") {
      return reinterpret_cast<void*>(+[](GLsizei n, const GLuint* textures) {
        delete_textures_calls += n;
      });
    }
    return kMockResolverWithOffscreenMSAA(name);
  };

  auto compositor =
      CompositorOpenGL{engine(), resolver, /*enable_impeller=*/true};
  FlutterBackingStoreConfig config = {};
  FlutterBackingStore backing_store = {};

  EXPECT_CALL(*render_context(), MakeCurrent).WillOnce(Return(true));
  ASSERT_TRUE(compositor.CreateBackingStore(config, &backing_store));
  EXPECT_EQ(framebuffer_texture2d_calls, 0);
  EXPECT_EQ(framebuffer_texture2d_multisample_calls, 0);
  EXPECT_EQ(renderbuffer_storage_multisample_calls, 2);
  EXPECT_EQ(renderbuffer_storage_multisample_samples, 4);
  EXPECT_EQ(framebuffer_renderbuffer_calls, 3);

  ASSERT_TRUE(compositor.CollectBackingStore(&backing_store));
  EXPECT_EQ(delete_renderbuffers_calls, 2);
  EXPECT_EQ(delete_textures_calls, 0);
}

// OpenGL ES 2.0 rejects a sized internal format in glTexImage2D, so the
// texture gets the unsized format while the engine still receives the sized one
TEST_F(CompositorOpenGLTest, CreateBackingStoreGLES2Unsized) {
  UseHeadlessEngine();

  auto compositor = CompositorOpenGL{engine(), kRecordingResolverGLES2,
                                     /*enable_impeller=*/false};
  FlutterBackingStoreConfig config = {};
  FlutterBackingStore backing_store = {};

  EXPECT_CALL(*render_context(), MakeCurrent).WillOnce(Return(true));
  ASSERT_TRUE(compositor.CreateBackingStore(config, &backing_store));
  EXPECT_EQ(TexImage2DInternalFormats(), std::vector<GLint>{GL_BGRA_EXT});
  EXPECT_EQ(backing_store.open_gl.framebuffer.target,
            static_cast<uint32_t>(GL_BGRA8_EXT));
  ASSERT_TRUE(compositor.CollectBackingStore(&backing_store));
}

TEST_F(CompositorOpenGLTest, CreateBackingStoreImpellerGLES2Unsized) {
  UseHeadlessEngine();

  auto compositor = CompositorOpenGL{engine(), kRecordingResolverGLES2,
                                     /*enable_impeller=*/true};
  FlutterBackingStoreConfig config = {};
  FlutterBackingStore backing_store = {};

  EXPECT_CALL(*render_context(), MakeCurrent).WillOnce(Return(true));
  ASSERT_TRUE(compositor.CreateBackingStore(config, &backing_store));
  EXPECT_EQ(TexImage2DInternalFormats(), std::vector<GLint>{GL_BGRA_EXT});
  ASSERT_TRUE(compositor.CollectBackingStore(&backing_store));
}

TEST_F(CompositorOpenGLTest, CreateBackingStoreGLES3Sized) {
  UseHeadlessEngine();

  auto compositor = CompositorOpenGL{engine(), kRecordingResolverGLES3,
                                     /*enable_impeller=*/false};
  FlutterBackingStoreConfig config = {};
  FlutterBackingStore backing_store = {};

  EXPECT_CALL(*render_context(), MakeCurrent).WillOnce(Return(true));
  ASSERT_TRUE(compositor.CreateBackingStore(config, &backing_store));
  EXPECT_EQ(TexImage2DInternalFormats(), std::vector<GLint>{GL_RGBA8});
  ASSERT_TRUE(compositor.CollectBackingStore(&backing_store));
}

TEST_F(CompositorOpenGLTest, InitializationFailure) {
  UseHeadlessEngine();

  auto compositor =
      CompositorOpenGL{engine(), kMockResolver, /*enable_impeller=*/false};

  FlutterBackingStoreConfig config = {};
  FlutterBackingStore backing_store = {};

  EXPECT_CALL(*render_context(), MakeCurrent).WillOnce(Return(false));
  EXPECT_FALSE(compositor.CreateBackingStore(config, &backing_store));
}

TEST_F(CompositorOpenGLTest, InitializationRequiresBlit) {
  UseHeadlessEngine();

  const impeller::ProcTableGLES::Resolver resolver = [](const char* name) {
    std::string function_name{name};

    if (function_name == "glBlitFramebuffer" ||
        function_name == "glBlitFramebufferANGLE") {
      return (void*)nullptr;
    }

    return kMockResolver(name);
  };

  auto compositor =
      CompositorOpenGL{engine(), resolver, /*enable_impeller=*/false};

  FlutterBackingStoreConfig config = {};
  FlutterBackingStore backing_store = {};

  EXPECT_CALL(*render_context(), MakeCurrent).WillOnce(Return(true));
  ASSERT_FALSE(compositor.CreateBackingStore(config, &backing_store));
}

TEST_F(CompositorOpenGLTest, Present) {
  UseEngineWithView();

  auto compositor =
      CompositorOpenGL{engine(), kMockResolver, /*enable_impeller=*/false};

  FlutterBackingStoreConfig config = {};
  FlutterBackingStore backing_store = {};

  EXPECT_CALL(*render_context(), MakeCurrent).WillOnce(Return(true));
  ASSERT_TRUE(compositor.CreateBackingStore(config, &backing_store));

  FlutterLayer layer = {};
  layer.type = kFlutterLayerContentTypeBackingStore;
  layer.backing_store = &backing_store;
  const FlutterLayer* layer_ptr = &layer;

  EXPECT_CALL(*surface(), IsValid).WillRepeatedly(Return(true));
  EXPECT_CALL(*surface(), MakeCurrent).WillOnce(Return(true));
  EXPECT_CALL(*surface(), SwapBuffers).WillOnce(Return(true));
  EXPECT_TRUE(compositor.Present(view(), &layer_ptr, 1));

  ASSERT_TRUE(compositor.CollectBackingStore(&backing_store));
}

TEST_F(CompositorOpenGLTest, PresentEmpty) {
  UseEngineWithView();

  auto compositor =
      CompositorOpenGL{engine(), kMockResolver, /*enable_impeller=*/false};

  // The context will be bound twice: first to initialize the compositor, second
  // to clear the surface.
  EXPECT_CALL(*render_context(), MakeCurrent).WillOnce(Return(true));
  EXPECT_CALL(*surface(), IsValid).WillRepeatedly(Return(true));
  EXPECT_CALL(*surface(), MakeCurrent).WillOnce(Return(true));
  EXPECT_CALL(*surface(), SwapBuffers).WillOnce(Return(true));
  EXPECT_TRUE(compositor.Present(view(), nullptr, 0));
}

TEST_F(CompositorOpenGLTest, NoSurfaceIgnored) {
  UseEngineWithView(/*add_surface = */ false);

  auto compositor =
      CompositorOpenGL{engine(), kMockResolver, /*enable_impeller=*/false};

  FlutterBackingStoreConfig config = {};
  FlutterBackingStore backing_store = {};

  EXPECT_CALL(*render_context(), MakeCurrent).WillOnce(Return(true));
  ASSERT_TRUE(compositor.CreateBackingStore(config, &backing_store));

  FlutterLayer layer = {};
  layer.type = kFlutterLayerContentTypeBackingStore;
  layer.backing_store = &backing_store;
  const FlutterLayer* layer_ptr = &layer;

  EXPECT_FALSE(compositor.Present(view(), &layer_ptr, 1));

  ASSERT_TRUE(compositor.CollectBackingStore(&backing_store));
}

TEST_F(CompositorOpenGLTest, PresentUsingANGLEBlitExtension) {
  UseEngineWithView();

  bool resolved_ANGLE_blit = false;
  const impeller::ProcTableGLES::Resolver resolver =
      [&resolved_ANGLE_blit](const char* name) {
        std::string function_name{name};

        if (function_name == "glBlitFramebuffer") {
          return (void*)nullptr;
        } else if (function_name == "glBlitFramebufferANGLE") {
          resolved_ANGLE_blit = true;
          return reinterpret_cast<void*>(&DoNothing);
        }

        return kMockResolver(name);
      };

  auto compositor =
      CompositorOpenGL{engine(), resolver, /*enable_impeller=*/false};

  FlutterBackingStoreConfig config = {};
  FlutterBackingStore backing_store = {};

  EXPECT_CALL(*render_context(), MakeCurrent).WillOnce(Return(true));
  ASSERT_TRUE(compositor.CreateBackingStore(config, &backing_store));

  FlutterLayer layer = {};
  layer.type = kFlutterLayerContentTypeBackingStore;
  layer.backing_store = &backing_store;
  const FlutterLayer* layer_ptr = &layer;

  EXPECT_CALL(*surface(), IsValid).WillRepeatedly(Return(true));
  EXPECT_CALL(*surface(), MakeCurrent).WillOnce(Return(true));
  EXPECT_CALL(*surface(), SwapBuffers).WillOnce(Return(true));
  EXPECT_TRUE(compositor.Present(view(), &layer_ptr, 1));
  EXPECT_TRUE(resolved_ANGLE_blit);

  ASSERT_TRUE(compositor.CollectBackingStore(&backing_store));
}

}  // namespace testing
}  // namespace flutter
