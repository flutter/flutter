// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/android_mutators_mapper.h"

#include <utility>

#include "flutter/display_list/geometry/dl_path.h"
#include "flutter/fml/logging.h"
#include "flutter/fml/platform/android/jni_util.h"

namespace flutter {

struct AndroidMutatorsMapper::JniBindings {
  fml::jni::ScopedJavaGlobalRef<jclass> mutators_stack_class;
  jmethodID mutators_stack_init_method = nullptr;
  jmethodID mutators_stack_push_transform_method = nullptr;
  jmethodID mutators_stack_push_cliprect_method = nullptr;
  jmethodID mutators_stack_push_cliprrect_method = nullptr;
  jmethodID mutators_stack_push_opacity_method = nullptr;
  jmethodID mutators_stack_push_clippath_method = nullptr;

  fml::jni::ScopedJavaGlobalRef<jclass> path_class;
  jmethodID path_constructor = nullptr;
  jmethodID path_set_fill_type_method = nullptr;
  jmethodID path_move_to_method = nullptr;
  jmethodID path_line_to_method = nullptr;
  jmethodID path_quad_to_method = nullptr;
  jmethodID path_cubic_to_method = nullptr;
  jmethodID path_conic_to_method = nullptr;
  jmethodID path_close_method = nullptr;

  fml::jni::ScopedJavaGlobalRef<jclass> path_fill_type_class;
  jfieldID path_fill_type_winding_field = nullptr;
  jfieldID path_fill_type_even_odd_field = nullptr;
};

// Converts a DisplayList path into an android.graphics.Path via JNI, tracking
// whether all JNI operations succeeded without throwing an exception.
class AndroidMutatorsMapper::PathReceiver final : public DlPathReceiver {
 public:
  PathReceiver(JNIEnv* env, const AndroidMutatorsMapper::JniBindings& bindings)
      : env_(env),
        bindings_(bindings),
        android_path_(env,
                      env->NewObject(bindings.path_class.obj(),
                                     bindings.path_constructor)),
        valid_(fml::jni::CheckException(env) && !android_path_.is_null()) {}

  void SetFillType(DlPathFillType type) {
    if (!valid_) {
      return;
    }
    jfieldID fill_type_field_id = nullptr;
    switch (type) {
      case DlPathFillType::kOdd:
        fill_type_field_id = bindings_.path_fill_type_even_odd_field;
        break;
      case DlPathFillType::kNonZero:
        fill_type_field_id = bindings_.path_fill_type_winding_field;
        break;
      default:
        // DlPathFillType does not have corresponding kInverseEvenOdd or
        // kInverseWinding fill types.
        return;
    }

    // Get the static enum field value (Path.FillType.WINDING or
    // Path.FillType.EVEN_ODD).
    fml::jni::ScopedJavaLocalRef<jobject> fill_type_enum(
        env_, env_->GetStaticObjectField(bindings_.path_fill_type_class.obj(),
                                         fill_type_field_id));
    if (!fml::jni::CheckException(env_) || fill_type_enum.is_null()) {
      valid_ = false;
      return;
    }

    // Call Path.setFillType(Path.FillType).
    env_->CallVoidMethod(android_path_.obj(),
                         bindings_.path_set_fill_type_method,
                         fill_type_enum.obj());
    valid_ = fml::jni::CheckException(env_);
  }

  void MoveTo(const DlPoint& p2, bool will_be_closed) override {
    if (!valid_) {
      return;
    }
    env_->CallVoidMethod(android_path_.obj(), bindings_.path_move_to_method,
                         p2.x, p2.y);
    valid_ = fml::jni::CheckException(env_);
  }

  void LineTo(const DlPoint& p2) override {
    if (!valid_) {
      return;
    }
    env_->CallVoidMethod(android_path_.obj(), bindings_.path_line_to_method,
                         p2.x, p2.y);
    valid_ = fml::jni::CheckException(env_);
  }

  void QuadTo(const DlPoint& cp, const DlPoint& p2) override {
    if (!valid_) {
      return;
    }
    env_->CallVoidMethod(android_path_.obj(), bindings_.path_quad_to_method,  //
                         cp.x, cp.y, p2.x, p2.y);
    valid_ = fml::jni::CheckException(env_);
  }

  bool ConicTo(const DlPoint& cp, const DlPoint& p2, DlScalar weight) override {
    if (!valid_) {
      // Return true to stop DlPath::Dispatch from decomposing into QuadTo calls
      // after a failure has already occurred.
      return true;
    }
    if (bindings_.path_conic_to_method == nullptr) {
      return false;
    }
    env_->CallVoidMethod(android_path_.obj(),
                         bindings_.path_conic_to_method,  //
                         cp.x, cp.y, p2.x, p2.y, weight);
    valid_ = fml::jni::CheckException(env_);
    return true;
  }

  void CubicTo(const DlPoint& cp1,
               const DlPoint& cp2,
               const DlPoint& p2) override {
    if (!valid_) {
      return;
    }
    env_->CallVoidMethod(android_path_.obj(),
                         bindings_.path_cubic_to_method,  //
                         cp1.x, cp1.y, cp2.x, cp2.y, p2.x, p2.y);
    valid_ = fml::jni::CheckException(env_);
  }

  void Close() override {
    if (!valid_) {
      return;
    }
    env_->CallVoidMethod(android_path_.obj(), bindings_.path_close_method);
    valid_ = fml::jni::CheckException(env_);
  }

  bool IsValid() const { return valid_; }
  jobject Path() const { return android_path_.obj(); }

 private:
  JNIEnv* env_;
  const AndroidMutatorsMapper::JniBindings& bindings_;
  fml::jni::ScopedJavaLocalRef<jobject> android_path_;
  bool valid_;
};

namespace {

// Process-wide registered mapper. Intentionally not destroyed at process exit
// so JNI global references are not deleted after JVM shutdown.
static AndroidMutatorsMapper* g_mutators_mapper = nullptr;

bool FindClassGlobalRef(JNIEnv* env,
                        const char* class_name,
                        const char* error_message,
                        fml::jni::ScopedJavaGlobalRef<jclass>* out_ref) {
  fml::jni::ScopedJavaLocalRef<jclass> local_class(env,
                                                   env->FindClass(class_name));
  if (local_class.is_null()) {
    fml::jni::ClearException(env, true);
    FML_LOG(ERROR) << error_message;
    return false;
  }
  out_ref->Reset(env, local_class.obj());
  if (out_ref->is_null()) {
    fml::jni::ClearException(env, true);
    FML_LOG(ERROR) << error_message;
    return false;
  }
  return true;
}

bool FindMethodId(JNIEnv* env,
                  jclass clazz,
                  const char* method_name,
                  const char* signature,
                  const char* error_message,
                  jmethodID* out_method) {
  *out_method = env->GetMethodID(clazz, method_name, signature);
  if (*out_method == nullptr) {
    fml::jni::ClearException(env, true);
    FML_LOG(ERROR) << error_message;
    return false;
  }
  return true;
}

bool FindStaticFieldId(JNIEnv* env,
                       jclass clazz,
                       const char* field_name,
                       const char* signature,
                       const char* error_message,
                       jfieldID* out_field) {
  *out_field = env->GetStaticFieldID(clazz, field_name, signature);
  if (*out_field == nullptr) {
    fml::jni::ClearException(env, true);
    FML_LOG(ERROR) << error_message;
    return false;
  }
  return true;
}

}  // namespace

AndroidMutatorsMapper::AndroidMutatorsMapper(
    std::unique_ptr<JniBindings> bindings)
    : bindings_(std::move(bindings)) {}

AndroidMutatorsMapper::~AndroidMutatorsMapper() = default;

std::unique_ptr<AndroidMutatorsMapper> AndroidMutatorsMapper::Create(
    JNIEnv* env) {
  if (env == nullptr) {
    FML_LOG(ERROR) << "No JNIEnv provided";
    return nullptr;
  }

  auto bindings = std::make_unique<JniBindings>();

  if (!FindClassGlobalRef(
          env, "io/flutter/embedding/engine/mutatorsstack/FlutterMutatorsStack",
          "Could not locate FlutterMutatorsStack",
          &bindings->mutators_stack_class)) {
    return nullptr;
  }
  if (!FindMethodId(env, bindings->mutators_stack_class.obj(), "<init>", "()V",
                    "Could not locate FlutterMutatorsStack.init method",
                    &bindings->mutators_stack_init_method)) {
    return nullptr;
  }
  if (!FindMethodId(
          env, bindings->mutators_stack_class.obj(), "pushTransform", "([F)V",
          "Could not locate FlutterMutatorsStack.pushTransform method",
          &bindings->mutators_stack_push_transform_method)) {
    return nullptr;
  }
  if (!FindMethodId(env, bindings->mutators_stack_class.obj(), "pushClipRect",
                    "(FFFF)V",
                    "Could not locate FlutterMutatorsStack.pushClipRect method",
                    &bindings->mutators_stack_push_cliprect_method)) {
    return nullptr;
  }
  if (!FindMethodId(
          env, bindings->mutators_stack_class.obj(), "pushClipRRect",
          "(FFFF[F)V",
          "Could not locate FlutterMutatorsStack.pushClipRRect method",
          &bindings->mutators_stack_push_cliprrect_method)) {
    return nullptr;
  }
  if (!FindMethodId(env, bindings->mutators_stack_class.obj(), "pushOpacity",
                    "(F)V",
                    "Could not locate FlutterMutatorsStack.pushOpacity method",
                    &bindings->mutators_stack_push_opacity_method)) {
    return nullptr;
  }
  if (!FindMethodId(env, bindings->mutators_stack_class.obj(), "pushClipPath",
                    "(Landroid/graphics/Path;)V",
                    "Could not locate FlutterMutatorsStack.pushClipPath method",
                    &bindings->mutators_stack_push_clippath_method)) {
    return nullptr;
  }

  // Android Path class and methods.
  if (!FindClassGlobalRef(env, "android/graphics/Path",
                          "Could not locate android.graphics.Path class",
                          &bindings->path_class)) {
    return nullptr;
  }
  if (!FindMethodId(env, bindings->path_class.obj(), "<init>", "()V",
                    "Could not locate android.graphics.Path constructor",
                    &bindings->path_constructor)) {
    return nullptr;
  }
  if (!FindMethodId(env, bindings->path_class.obj(), "setFillType",
                    "(Landroid/graphics/Path$FillType;)V",
                    "Could not locate android.graphics.Path.setFillType method",
                    &bindings->path_set_fill_type_method)) {
    return nullptr;
  }
  if (!FindMethodId(env, bindings->path_class.obj(), "moveTo", "(FF)V",
                    "Could not locate android.graphics.Path.moveTo method",
                    &bindings->path_move_to_method)) {
    return nullptr;
  }
  if (!FindMethodId(env, bindings->path_class.obj(), "lineTo", "(FF)V",
                    "Could not locate android.graphics.Path.lineTo method",
                    &bindings->path_line_to_method)) {
    return nullptr;
  }
  if (!FindMethodId(env, bindings->path_class.obj(), "quadTo", "(FFFF)V",
                    "Could not locate android.graphics.Path.quadTo method",
                    &bindings->path_quad_to_method)) {
    return nullptr;
  }
  if (!FindMethodId(env, bindings->path_class.obj(), "cubicTo", "(FFFFFF)V",
                    "Could not locate android.graphics.Path.cubicTo method",
                    &bindings->path_cubic_to_method)) {
    return nullptr;
  }

  // Ensure we don't have any pending exceptions before probing optional API 34+
  // Path.conicTo.
  if (!fml::jni::CheckException(env)) {
    return nullptr;
  }
  bindings->path_conic_to_method =
      env->GetMethodID(bindings->path_class.obj(), "conicTo", "(FFFFF)V");
  if (bindings->path_conic_to_method == nullptr) {
    // Continue on as this method may not exist prior to API 34.
    fml::jni::ClearException(env, true);
  }

  if (!FindMethodId(env, bindings->path_class.obj(), "close", "()V",
                    "Could not locate android.graphics.Path.close method",
                    &bindings->path_close_method)) {
    return nullptr;
  }

  if (!FindClassGlobalRef(
          env, "android/graphics/Path$FillType",
          "Could not locate android.graphics.Path$FillType class",
          &bindings->path_fill_type_class)) {
    return nullptr;
  }
  if (!FindStaticFieldId(env, bindings->path_fill_type_class.obj(), "WINDING",
                         "Landroid/graphics/Path$FillType;",
                         "Could not locate Path.FillType.WINDING field",
                         &bindings->path_fill_type_winding_field)) {
    return nullptr;
  }
  if (!FindStaticFieldId(env, bindings->path_fill_type_class.obj(), "EVEN_ODD",
                         "Landroid/graphics/Path$FillType;",
                         "Could not locate Path.FillType.EVEN_ODD field",
                         &bindings->path_fill_type_even_odd_field)) {
    return nullptr;
  }

  return std::unique_ptr<AndroidMutatorsMapper>(
      new AndroidMutatorsMapper(std::move(bindings)));
}

bool AndroidMutatorsMapper::Register(JNIEnv* env) {
  auto mapper = Create(env);
  if (!mapper) {
    return false;
  }
  delete g_mutators_mapper;
  g_mutators_mapper = mapper.release();
  return true;
}

fml::jni::ScopedJavaLocalRef<jobject>
AndroidMutatorsMapper::ToJavaMutatorsStack(
    JNIEnv* env,
    const MutatorsStack& mutators_stack) {
  FML_DCHECK(g_mutators_mapper != nullptr);
  if (g_mutators_mapper == nullptr) {
    return fml::jni::ScopedJavaLocalRef<jobject>();
  }
  return g_mutators_mapper->BuildJavaMutatorsStack(env, mutators_stack);
}

fml::jni::ScopedJavaLocalRef<jobject>
AndroidMutatorsMapper::BuildJavaMutatorsStack(
    JNIEnv* env,
    const MutatorsStack& mutators_stack) const {
  if (env == nullptr || bindings_ == nullptr) {
    return fml::jni::ScopedJavaLocalRef<jobject>();
  }

  fml::jni::ScopedJavaLocalRef<jobject> java_mutators_stack(
      env, env->NewObject(bindings_->mutators_stack_class.obj(),
                          bindings_->mutators_stack_init_method));
  if (!fml::jni::CheckException(env) || java_mutators_stack.is_null()) {
    java_mutators_stack.Reset();
    return java_mutators_stack;
  }

  if (!PopulateJavaMutatorsStack(env, java_mutators_stack.obj(),
                                 mutators_stack)) {
    java_mutators_stack.Reset();
  }
  return java_mutators_stack;
}

bool AndroidMutatorsMapper::PopulateJavaMutatorsStack(
    JNIEnv* env,
    jobject java_mutators_stack,
    const MutatorsStack& mutators_stack) const {
  // Row-major 3x3 affine matrix element count for android.graphics.Matrix.
  constexpr jsize kAndroidMatrixElementCount = 9;
  // Four corner (x, y) radii pairs for FlutterMutatorsStack.pushClipRRect.
  constexpr jsize kRoundRectRadiiCount = 8;

  for (auto iter = mutators_stack.Begin(); iter != mutators_stack.End();
       ++iter) {
    switch ((*iter)->GetType()) {
      case MutatorType::kTransform: {
        const DlMatrix& matrix = (*iter)->GetMatrix();
        DlScalar matrix_array[kAndroidMatrixElementCount]{
            matrix.m[0], matrix.m[4], matrix.m[12],  //
            matrix.m[1], matrix.m[5], matrix.m[13],  //
            matrix.m[3], matrix.m[7], matrix.m[15],
        };
        fml::jni::ScopedJavaLocalRef<jfloatArray> transform_matrix(
            env, env->NewFloatArray(kAndroidMatrixElementCount));
        if (!fml::jni::CheckException(env) || transform_matrix.is_null()) {
          return false;
        }
        env->SetFloatArrayRegion(transform_matrix.obj(), 0,
                                 kAndroidMatrixElementCount, matrix_array);
        if (!fml::jni::CheckException(env)) {
          return false;
        }
        env->CallVoidMethod(java_mutators_stack,
                            bindings_->mutators_stack_push_transform_method,
                            transform_matrix.obj());
        if (!fml::jni::CheckException(env)) {
          return false;
        }
        break;
      }
      case MutatorType::kClipRect: {
        const DlRect& rect = (*iter)->GetRect();
        env->CallVoidMethod(java_mutators_stack,
                            bindings_->mutators_stack_push_cliprect_method,
                            rect.GetLeft(),   //
                            rect.GetTop(),    //
                            rect.GetRight(),  //
                            rect.GetBottom());
        if (!fml::jni::CheckException(env)) {
          return false;
        }
        break;
      }
      case MutatorType::kClipRRect:
      case MutatorType::kClipRSE: {
        const DlRoundRect& rrect = (*iter)->GetType() == MutatorType::kClipRRect
                                       ? (*iter)->GetRRect()
                                       : (*iter)->GetRSEApproximation();
        const DlRect& rect = rrect.GetBounds();
        const DlRoundingRadii& radii = rrect.GetRadii();
        SkScalar radiis[kRoundRectRadiiCount] = {
            radii.top_left.width,     radii.top_left.height,
            radii.top_right.width,    radii.top_right.height,
            radii.bottom_right.width, radii.bottom_right.height,
            radii.bottom_left.width,  radii.bottom_left.height,
        };
        fml::jni::ScopedJavaLocalRef<jfloatArray> radiis_array(
            env, env->NewFloatArray(kRoundRectRadiiCount));
        if (!fml::jni::CheckException(env) || radiis_array.is_null()) {
          return false;
        }
        env->SetFloatArrayRegion(radiis_array.obj(), 0, kRoundRectRadiiCount,
                                 radiis);
        if (!fml::jni::CheckException(env)) {
          return false;
        }
        env->CallVoidMethod(java_mutators_stack,
                            bindings_->mutators_stack_push_cliprrect_method,
                            rect.GetLeft(),    //
                            rect.GetTop(),     //
                            rect.GetRight(),   //
                            rect.GetBottom(),  //
                            radiis_array.obj());
        if (!fml::jni::CheckException(env)) {
          return false;
        }
        break;
      }
      case MutatorType::kOpacity: {
        float opacity = (*iter)->GetAlphaFloat();
        env->CallVoidMethod(java_mutators_stack,
                            bindings_->mutators_stack_push_opacity_method,
                            opacity);
        if (!fml::jni::CheckException(env)) {
          return false;
        }
        break;
      }
      case MutatorType::kClipPath: {
        auto& dl_path = (*iter)->GetPath();
        // The layer mutator mechanism should have already caught and
        // redirected these simplified path cases, which is important because
        // the conics they generate (in the case of oval and rrect) will
        // not match the results of an impeller path conversion very closely.
        FML_DCHECK(!dl_path.IsRect());
        FML_DCHECK(!dl_path.IsOval());
        FML_DCHECK(!dl_path.IsRoundRect());

        // Define and populate an Android Path with data from the DlPath.
        PathReceiver receiver(env, *bindings_);
        receiver.SetFillType(dl_path.GetFillType());
        dl_path.Dispatch(receiver);
        if (!receiver.IsValid()) {
          return false;
        }

        env->CallVoidMethod(java_mutators_stack,
                            bindings_->mutators_stack_push_clippath_method,
                            receiver.Path());
        if (!fml::jni::CheckException(env)) {
          return false;
        }
        break;
      }
      // TODO(cyanglaz): Implement other mutators.
      // https://github.com/flutter/flutter/issues/58426
      case MutatorType::kBackdropFilter:
      case MutatorType::kBackdropClipRect:
      case MutatorType::kBackdropClipRRect:
      case MutatorType::kBackdropClipRSuperellipse:
      case MutatorType::kBackdropClipPath:
        break;
    }
  }
  return true;
}

}  // namespace flutter
