// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_GLES_TEST_MOCK_GLES_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_GLES_TEST_MOCK_GLES_H_

#include <memory>
#include <optional>

#include "gmock/gmock.h"
#include "impeller/renderer/backend/gles/proc_table_gles.h"

namespace impeller {
namespace testing {

extern const ProcTableGLES::Resolver kMockResolverGLES;

/// A resolver that behaves like |kMockResolverGLES| but hides the hardware
/// instancing entry points, so the OpenGL ES backend exercises its
/// instanced-draw emulation fallback.
extern const ProcTableGLES::Resolver kMockResolverGLESWithoutInstancing;

class IMockGLESImpl {
 public:
  virtual ~IMockGLESImpl() = default;
  virtual void DeleteTextures(GLsizei size, const GLuint* queries) {}
  virtual void GenTextures(GLsizei n, GLuint* textures) {}
  virtual void BindTexture(GLenum target, GLuint texture) {}
  virtual void TexImage2D(GLenum target,
                          GLint level,
                          GLint internalformat,
                          GLsizei width,
                          GLsizei height,
                          GLint border,
                          GLenum format,
                          GLenum type,
                          const void* pixels) {}
  virtual void TexSubImage2D(GLenum target,
                             GLint level,
                             GLint xoffset,
                             GLint yoffset,
                             GLsizei width,
                             GLsizei height,
                             GLenum format,
                             GLenum type,
                             const void* pixels) {}
  virtual void GenFramebuffers(GLsizei n, GLuint* framebuffers) {}
  virtual void BindFramebuffer(GLenum target, GLuint framebuffer) {}
  virtual void FramebufferTexture2D(GLenum target,
                                    GLenum attachment,
                                    GLenum textarget,
                                    GLuint texture,
                                    GLint level) {}
  virtual GLenum CheckFramebufferStatus(GLenum target) {
    return GL_FRAMEBUFFER_COMPLETE;
  }
  virtual void ReadPixels(GLint x,
                          GLint y,
                          GLsizei width,
                          GLsizei height,
                          GLenum format,
                          GLenum type,
                          void* pixels) {}
  virtual void BlitFramebuffer(GLint src_x0,
                               GLint src_y0,
                               GLint src_x1,
                               GLint src_y1,
                               GLint dst_x0,
                               GLint dst_y0,
                               GLint dst_x1,
                               GLint dst_y1,
                               GLbitfield mask,
                               GLenum filter) {}
  virtual void DeleteFramebuffers(GLsizei n, const GLuint* framebuffers) {}
  virtual void ObjectLabelKHR(GLenum identifier,
                              GLuint name,
                              GLsizei length,
                              const GLchar* label) {}
  virtual void Uniform1fv(GLint location, GLsizei count, const GLfloat* value) {
  }
  virtual void Uniform2fv(GLint location, GLsizei count, const GLfloat* value) {
  }
  virtual void Uniform3fv(GLint location, GLsizei count, const GLfloat* value) {
  }
  virtual void Uniform4fv(GLint location, GLsizei count, const GLfloat* value) {
  }
  virtual void UniformMatrix2fv(GLint location,
                                GLsizei count,
                                GLboolean transpose,
                                const GLfloat* value) {}
  virtual void UniformMatrix3fv(GLint location,
                                GLsizei count,
                                GLboolean transpose,
                                const GLfloat* value) {}
  virtual void UniformMatrix4fv(GLint location,
                                GLsizei count,
                                GLboolean transpose,
                                const GLfloat* value) {}
  virtual void GenQueriesEXT(GLsizei n, GLuint* ids) {}
  virtual void BeginQueryEXT(GLenum target, GLuint id) {}
  virtual void EndQueryEXT(GLuint id) {}
  virtual void GetQueryObjectuivEXT(GLuint id, GLenum target, GLuint* result) {}
  virtual void GetQueryObjectui64vEXT(GLuint id,
                                      GLenum target,
                                      GLuint64* result) {}
  virtual void DeleteQueriesEXT(GLsizei size, const GLuint* queries) {}
  virtual void GenBuffers(GLsizei n, GLuint* buffers) {}
  virtual void DeleteBuffers(GLsizei n, const GLuint* buffers) {}
  virtual void BufferSubData(GLenum target,
                             GLintptr offset,
                             GLsizeiptr size,
                             const void* data) {}
  virtual GLboolean IsTexture(GLuint texture) { return true; }
  virtual GLboolean IsProgram(GLuint program) { return true; }
  virtual void DiscardFramebufferEXT(GLenum target,
                                     GLsizei numAttachments,
                                     const GLenum* attachments) {};
  virtual void InvalidateFramebuffer(GLenum target,
                                     GLsizei numAttachments,
                                     const GLenum* attachments) {};
  virtual void GetIntegerv(GLenum name, GLint* attachments) {};
  virtual void Viewport(GLint x, GLint y, GLsizei width, GLsizei height) {}
  virtual void DrawArrays(GLenum mode, GLint first, GLsizei count) {}
  virtual void DrawElements(GLenum mode,
                            GLsizei count,
                            GLenum type,
                            const void* indices) {}
  virtual void DrawArraysInstanced(GLenum mode,
                                   GLint first,
                                   GLsizei count,
                                   GLsizei instancecount) {}
  virtual void DrawElementsInstanced(GLenum mode,
                                     GLsizei count,
                                     GLenum type,
                                     const void* indices,
                                     GLsizei instancecount) {}
  virtual void VertexAttribDivisor(GLuint index, GLuint divisor) {}
  virtual void VertexAttribPointer(GLuint index,
                                   GLint size,
                                   GLenum type,
                                   GLboolean normalized,
                                   GLsizei stride,
                                   const void* pointer) {}
  virtual void VertexAttribIPointer(GLuint index,
                                    GLint size,
                                    GLenum type,
                                    GLsizei stride,
                                    const void* pointer) {}
  virtual void BindBufferRange(GLenum target,
                               GLuint index,
                               GLuint buffer,
                               GLintptr offset,
                               GLsizeiptr size) {}
  virtual void GetProgramiv(GLuint program, GLenum pname, GLint* params) {}
  virtual void GetActiveUniformBlockiv(GLuint program,
                                       GLuint uniformBlockIndex,
                                       GLenum pname,
                                       GLint* params) {}
  virtual void GetActiveUniformBlockName(GLuint program,
                                         GLuint uniformBlockIndex,
                                         GLsizei bufSize,
                                         GLsizei* length,
                                         GLchar* uniformBlockName) {}
  virtual GLuint GetUniformBlockIndex(GLuint program,
                                      const GLchar* uniformBlockName) {
    return 0;
  }
  virtual GLuint CreateShader(GLenum type) { return 0; }
  virtual GLuint CreateProgram() { return 0; }
  virtual void GetShaderiv(GLuint shader, GLenum pname, GLint* params) {}
  virtual void ActiveTexture(GLenum texture) {}
  virtual void Uniform1i(GLint location, GLint v0) {}
  virtual void GetActiveUniform(GLuint program,
                                GLuint index,
                                GLsizei bufSize,
                                GLsizei* length,
                                GLint* size,
                                GLenum* type,
                                GLchar* name) {}
  virtual GLint GetUniformLocation(GLuint program, const GLchar* name) {
    return -1;
  }
  virtual void TexParameteri(GLenum target, GLenum pname, GLint param) {}
  virtual void UseProgram(GLuint program) {}
  virtual void Enable(GLenum cap) {}
  virtual void Disable(GLenum cap) {}
  virtual void Scissor(GLint x, GLint y, GLsizei width, GLsizei height) {}
  virtual void ColorMask(GLboolean red,
                         GLboolean green,
                         GLboolean blue,
                         GLboolean alpha) {}
  virtual void BlendFuncSeparate(GLenum sfactorRGB,
                                 GLenum dfactorRGB,
                                 GLenum sfactorAlpha,
                                 GLenum dfactorAlpha) {}
  virtual void BlendEquationSeparate(GLenum modeRGB, GLenum modeAlpha) {}
  virtual void DepthFunc(GLenum func) {}
  virtual void DepthMask(GLboolean flag) {}
  virtual void StencilFuncSeparate(GLenum face,
                                   GLenum func,
                                   GLint ref,
                                   GLuint mask) {}
  virtual void StencilOpSeparate(GLenum face,
                                 GLenum sfail,
                                 GLenum dpfail,
                                 GLenum dppass) {}
  virtual void StencilMaskSeparate(GLenum face, GLuint mask) {}
};

class MockGLESImpl : public IMockGLESImpl {
 public:
  MOCK_METHOD(void,
              DeleteTextures,
              (GLsizei size, const GLuint* queries),
              (override));
  MOCK_METHOD(void, GenTextures, (GLsizei n, GLuint* textures), (override));
  MOCK_METHOD(void, BindTexture, (GLenum target, GLuint texture), (override));
  MOCK_METHOD(void,
              TexImage2D,
              (GLenum target,
               GLint level,
               GLint internalformat,
               GLsizei width,
               GLsizei height,
               GLint border,
               GLenum format,
               GLenum type,
               const void* pixels),
              (override));
  MOCK_METHOD(void,
              TexSubImage2D,
              (GLenum target,
               GLint level,
               GLint xoffset,
               GLint yoffset,
               GLsizei width,
               GLsizei height,
               GLenum format,
               GLenum type,
               const void* pixels),
              (override));
  MOCK_METHOD(void,
              GenFramebuffers,
              (GLsizei n, GLuint* framebuffers),
              (override));
  MOCK_METHOD(void,
              BindFramebuffer,
              (GLenum target, GLuint framebuffer),
              (override));
  MOCK_METHOD(void,
              FramebufferTexture2D,
              (GLenum target,
               GLenum attachment,
               GLenum textarget,
               GLuint texture,
               GLint level),
              (override));
  MOCK_METHOD(GLenum, CheckFramebufferStatus, (GLenum target), (override));
  MOCK_METHOD(void,
              ReadPixels,
              (GLint x,
               GLint y,
               GLsizei width,
               GLsizei height,
               GLenum format,
               GLenum type,
               void* pixels),
              (override));
  MOCK_METHOD(void,
              BlitFramebuffer,
              (GLint src_x0,
               GLint src_y0,
               GLint src_x1,
               GLint src_y1,
               GLint dst_x0,
               GLint dst_y0,
               GLint dst_x1,
               GLint dst_y1,
               GLbitfield mask,
               GLenum filter),
              (override));
  MOCK_METHOD(void,
              DeleteFramebuffers,
              (GLsizei n, const GLuint* framebuffers),
              (override));
  MOCK_METHOD(
      void,
      ObjectLabelKHR,
      (GLenum identifier, GLuint name, GLsizei length, const GLchar* label),
      (override));
  MOCK_METHOD(void,
              Uniform1fv,
              (GLint location, GLsizei count, const GLfloat* value),
              (override));
  MOCK_METHOD(void,
              Uniform2fv,
              (GLint location, GLsizei count, const GLfloat* value),
              (override));
  MOCK_METHOD(void,
              Uniform3fv,
              (GLint location, GLsizei count, const GLfloat* value),
              (override));
  MOCK_METHOD(void,
              Uniform4fv,
              (GLint location, GLsizei count, const GLfloat* value),
              (override));
  MOCK_METHOD(void,
              UniformMatrix2fv,
              (GLint location,
               GLsizei count,
               GLboolean transpose,
               const GLfloat* value),
              (override));
  MOCK_METHOD(void,
              UniformMatrix3fv,
              (GLint location,
               GLsizei count,
               GLboolean transpose,
               const GLfloat* value),
              (override));
  MOCK_METHOD(void,
              UniformMatrix4fv,
              (GLint location,
               GLsizei count,
               GLboolean transpose,
               const GLfloat* value),
              (override));
  MOCK_METHOD(void, GenQueriesEXT, (GLsizei n, GLuint* ids), (override));
  MOCK_METHOD(void, BeginQueryEXT, (GLenum target, GLuint id), (override));
  MOCK_METHOD(void, EndQueryEXT, (GLuint id), (override));
  MOCK_METHOD(void,
              GetQueryObjectuivEXT,
              (GLuint id, GLenum target, GLuint* result),
              (override));
  MOCK_METHOD(void,
              GetQueryObjectui64vEXT,
              (GLuint id, GLenum target, GLuint64* result),
              (override));
  MOCK_METHOD(void,
              DeleteQueriesEXT,
              (GLsizei size, const GLuint* queries),
              (override));
  MOCK_METHOD(void, GenBuffers, (GLsizei n, GLuint* buffers), (override));
  MOCK_METHOD(void,
              DeleteBuffers,
              (GLsizei n, const GLuint* buffers),
              (override));
  MOCK_METHOD(
      void,
      BufferSubData,
      (GLenum target, GLintptr offset, GLsizeiptr size, const void* data),
      (override));
  MOCK_METHOD(GLboolean, IsTexture, (GLuint texture), (override));
  MOCK_METHOD(GLboolean, IsProgram, (GLuint program), (override));
  MOCK_METHOD(void,
              DiscardFramebufferEXT,
              (GLenum target,
               GLsizei numAttachments,
               const GLenum* attachments),
              (override));
  MOCK_METHOD(void,
              InvalidateFramebuffer,
              (GLenum target,
               GLsizei numAttachments,
               const GLenum* attachments),
              (override));
  MOCK_METHOD(void, GetIntegerv, (GLenum name, GLint* value), (override));
  MOCK_METHOD(void,
              Viewport,
              (GLint x, GLint y, GLsizei width, GLsizei height),
              (override));
  MOCK_METHOD(void,
              DrawArrays,
              (GLenum mode, GLint first, GLsizei count),
              (override));
  MOCK_METHOD(void,
              DrawElements,
              (GLenum mode, GLsizei count, GLenum type, const void* indices),
              (override));
  MOCK_METHOD(void,
              DrawArraysInstanced,
              (GLenum mode, GLint first, GLsizei count, GLsizei instancecount),
              (override));
  MOCK_METHOD(void,
              DrawElementsInstanced,
              (GLenum mode,
               GLsizei count,
               GLenum type,
               const void* indices,
               GLsizei instancecount),
              (override));
  MOCK_METHOD(void,
              VertexAttribDivisor,
              (GLuint index, GLuint divisor),
              (override));
  MOCK_METHOD(void,
              BindBufferRange,
              (GLenum target,
               GLuint index,
               GLuint buffer,
               GLintptr offset,
               GLsizeiptr size),
              (override));
  MOCK_METHOD(void,
              GetProgramiv,
              (GLuint program, GLenum pname, GLint* params),
              (override));
  MOCK_METHOD(
      void,
      GetActiveUniformBlockiv,
      (GLuint program, GLuint uniformBlockIndex, GLenum pname, GLint* params),
      (override));
  MOCK_METHOD(void,
              GetActiveUniformBlockName,
              (GLuint program,
               GLuint uniformBlockIndex,
               GLsizei bufSize,
               GLsizei* length,
               GLchar* uniformBlockName),
              (override));
  MOCK_METHOD(GLuint,
              GetUniformBlockIndex,
              (GLuint program, const GLchar* uniformBlockName),
              (override));
  MOCK_METHOD(GLuint, CreateShader, (GLenum type), (override));
  MOCK_METHOD(GLuint, CreateProgram, (), (override));
  MOCK_METHOD(void,
              GetShaderiv,
              (GLuint shader, GLenum pname, GLint* params),
              (override));
  MOCK_METHOD(void, ActiveTexture, (GLenum texture), (override));
  MOCK_METHOD(void, Uniform1i, (GLint location, GLint v0), (override));
  MOCK_METHOD(void,
              GetActiveUniform,
              (GLuint program,
               GLuint index,
               GLsizei bufSize,
               GLsizei* length,
               GLint* size,
               GLenum* type,
               GLchar* name),
              (override));
  MOCK_METHOD(GLint,
              GetUniformLocation,
              (GLuint program, const GLchar* name),
              (override));
  MOCK_METHOD(void,
              TexParameteri,
              (GLenum target, GLenum pname, GLint param),
              (override));
  MOCK_METHOD(void, UseProgram, (GLuint program), (override));
  MOCK_METHOD(void, Enable, (GLenum cap), (override));
  MOCK_METHOD(void, Disable, (GLenum cap), (override));
  MOCK_METHOD(void,
              Scissor,
              (GLint x, GLint y, GLsizei width, GLsizei height),
              (override));
  MOCK_METHOD(void,
              ColorMask,
              (GLboolean red, GLboolean green, GLboolean blue, GLboolean alpha),
              (override));
  MOCK_METHOD(void,
              BlendFuncSeparate,
              (GLenum sfactorRGB,
               GLenum dfactorRGB,
               GLenum sfactorAlpha,
               GLenum dfactorAlpha),
              (override));
  MOCK_METHOD(void,
              BlendEquationSeparate,
              (GLenum modeRGB, GLenum modeAlpha),
              (override));
  MOCK_METHOD(void, DepthFunc, (GLenum func), (override));
  MOCK_METHOD(void, DepthMask, (GLboolean flag), (override));
  MOCK_METHOD(void,
              StencilFuncSeparate,
              (GLenum face, GLenum func, GLint ref, GLuint mask),
              (override));
  MOCK_METHOD(void,
              StencilOpSeparate,
              (GLenum face, GLenum sfail, GLenum dpfail, GLenum dppass),
              (override));
  MOCK_METHOD(void,
              StencilMaskSeparate,
              (GLenum face, GLuint mask),
              (override));
  MOCK_METHOD(void,
              VertexAttribPointer,
              (GLuint index,
               GLint size,
               GLenum type,
               GLboolean normalized,
               GLsizei stride,
               const void* pointer),
              (override));
  MOCK_METHOD(void,
              VertexAttribIPointer,
              (GLuint index,
               GLint size,
               GLenum type,
               GLsizei stride,
               const void* pointer),
              (override));
};

/// @brief      Provides a mocked version of the |ProcTableGLES| class.
///
/// Typically, Open GLES at runtime will be provided the host's GLES bindings
/// (as function pointers). This class maintains a set of function pointers that
/// appear to be GLES functions, but are actually just stubs that record
/// invocations.
///
/// See `README.md` for more information.
class MockGLES final {
 public:
  static std::shared_ptr<MockGLES> Init(
      std::unique_ptr<MockGLESImpl> impl,
      const std::optional<std::vector<const char*>>& extensions = std::nullopt,
      const char* version_string = "OpenGL ES 3.0",
      const char* renderer_string = "");

  /// @brief      Returns an initialized |MockGLES| instance.
  ///
  /// This method overwrites mocked global GLES function pointers to record
  /// invocations on this instance of |MockGLES|. As such, it should only be
  /// called once per test.
  static std::shared_ptr<MockGLES> Init(
      const std::optional<std::vector<const char*>>& extensions = std::nullopt,
      const char* version_string = "OpenGL ES 3.0",
      ProcTableGLES::Resolver resolver = kMockResolverGLES,
      const char* renderer_string = "");

  /// @brief      Returns a configured |ProcTableGLES| instance.
  const ProcTableGLES& GetProcTable() const { return proc_table_; }

  ~MockGLES();

  IMockGLESImpl* GetImpl() { return impl_.get(); }

 private:
  friend void RecordGLCall(const char* name);
  friend void mockGenTextures(GLsizei n, GLuint* textures);

  explicit MockGLES(ProcTableGLES::Resolver resolver = kMockResolverGLES);

  ProcTableGLES proc_table_;
  std::unique_ptr<IMockGLESImpl> impl_;

  MockGLES(const MockGLES&) = delete;

  MockGLES& operator=(const MockGLES&) = delete;
};

}  // namespace testing
}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_GLES_TEST_MOCK_GLES_H_
