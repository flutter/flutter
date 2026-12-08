// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_ANDROID_ANDROID_MUTATORS_MAPPER_H_
#define FLUTTER_SHELL_PLATFORM_ANDROID_ANDROID_MUTATORS_MAPPER_H_

#include <jni.h>

#include <memory>

#include "flutter/flow/embedded_views.h"
#include "flutter/fml/macros.h"
#include "flutter/fml/platform/android/scoped_java_ref.h"

namespace flutter {

// Marshals Flutter platform view MutatorsStacks (including DisplayList clip
// paths) into Java FlutterMutatorsStack instances via JNI.
class AndroidMutatorsMapper {
 public:
  // Resolves and caches the process-wide JNI class, method, and field IDs for
  // FlutterMutatorsStack, android.graphics.Path, and Path.FillType.
  // Returns false if any required class, method, or field cannot be found.
  static bool Register(JNIEnv* env);

  // Creates an isolated mapper instance with resolved JNI bindings. Exposed for
  // unit tests so each test can configure distinct JNI capabilities (such as
  // Path.conicTo availability) without mutating process-wide state.
  static std::unique_ptr<AndroidMutatorsMapper> Create(JNIEnv* env);

  // Builds a Java FlutterMutatorsStack using the process-wide mapper registered
  // via Register(). Returns a null local ref if Register() has not succeeded or
  // if any JNI allocation or method call fails (after clearing the exception).
  static fml::jni::ScopedJavaLocalRef<jobject> ToJavaMutatorsStack(
      JNIEnv* env,
      const MutatorsStack& mutators_stack);

  ~AndroidMutatorsMapper();

  // Builds a Java FlutterMutatorsStack populated from |mutators_stack| using
  // this mapper's JNI bindings. Returns a null local ref (after clearing any
  // pending JNI exception) if any JNI allocation or method call fails.
  fml::jni::ScopedJavaLocalRef<jobject> BuildJavaMutatorsStack(
      JNIEnv* env,
      const MutatorsStack& mutators_stack) const;

 private:
  struct JniBindings;
  class PathReceiver;

  explicit AndroidMutatorsMapper(std::unique_ptr<JniBindings> bindings);

  bool PopulateJavaMutatorsStack(JNIEnv* env,
                                 jobject java_mutators_stack,
                                 const MutatorsStack& mutators_stack) const;

  std::unique_ptr<JniBindings> bindings_;

  FML_DISALLOW_COPY_AND_ASSIGN(AndroidMutatorsMapper);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_ANDROID_MUTATORS_MAPPER_H_
