// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.engine.mutatorsstack;

import static io.flutter.Build.API_LEVELS;

import android.graphics.Matrix;
import android.graphics.Path;
import android.graphics.RectF;
import android.os.Build;
import androidx.annotation.Keep;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.ArrayList;
import java.util.List;

/**
 * The mutator stack containing a list of mutators
 *
 * <p>The mutators can be applied to a {@link io.flutter.plugin.platform.PlatformView} to perform a
 * series mutations. See {@link FlutterMutatorsStack.FlutterMutator} for informations on Mutators.
 */
@Keep
public class FlutterMutatorsStack {
  /**
   * The type of a Mutator See {@link FlutterMutatorsStack.FlutterMutator} for informations on
   * Mutators.
   */
  public enum FlutterMutatorType {
    CLIP_RECT,
    CLIP_RRECT,
    CLIP_PATH,
    TRANSFORM,
    OPACITY
  }

  /**
   * A class represents a mutator
   *
   * <p>A mutator contains information of a single mutation operation that can be applied to a
   * {@link io.flutter.plugin.platform.PlatformView}. See {@link
   * FlutterMutatorsStack.FlutterMutator} for informations on Mutators.
   */
  public class FlutterMutator {

    @Nullable private Matrix matrix;
    @Nullable private RectF rect;
    @Nullable private Path path;
    @Nullable private float[] radiis;
    private float opacity = 1.f;

    private FlutterMutatorType type;

    /**
     * Initialize a clip rect mutator.
     *
     * @param rect the rect to be clipped.
     */
    public FlutterMutator(RectF rect) {
      this.type = FlutterMutatorType.CLIP_RECT;
      this.rect = rect;
    }

    /**
     * Initialize a clip rrect mutator.
     *
     * @param rect the rect of the rrect
     * @param radiis the radiis of the rrect. Array of 8 values, 4 pairs of [X,Y]. This value cannot
     *     be null.
     */
    public FlutterMutator(RectF rect, float[] radiis) {
      this.type = FlutterMutatorType.CLIP_RRECT;
      this.rect = rect;
      this.radiis = radiis;
    }

    /**
     * Initialize a clip path mutator.
     *
     * @param path the path to be clipped.
     */
    public FlutterMutator(Path path) {
      this.type = FlutterMutatorType.CLIP_PATH;
      this.path = path;
    }

    /**
     * Initialize a transform mutator.
     *
     * @param matrix the transform matrix to apply.
     */
    public FlutterMutator(Matrix matrix) {
      this.type = FlutterMutatorType.TRANSFORM;
      this.matrix = matrix;
    }

    /**
     * Initialize an opacity mutator.
     *
     * @param opacity the opacity value to apply. The value must be between 0 and 1, inclusive.
     */
    public FlutterMutator(float opacity) {
      this.type = FlutterMutatorType.OPACITY;
      this.opacity = opacity;
    }

    /**
     * Get the mutator type.
     *
     * @return The type of the mutator.
     */
    public FlutterMutatorType getType() {
      return type;
    }

    /**
     * Get the rect of the mutator if the {@link #getType()} returns FlutterMutatorType.CLIP_RECT.
     *
     * @return the clipping rect if the type is FlutterMutatorType.CLIP_RECT; otherwise null.
     */
    public RectF getRect() {
      return rect;
    }

    /**
     * Get the path of the mutator if the {@link #getType()} returns FlutterMutatorType.CLIP_PATH.
     *
     * @return the clipping path if the type is FlutterMutatorType.CLIP_PATH; otherwise null.
     */
    public Path getPath() {
      return path;
    }

    /**
     * Get the matrix of the mutator if the {@link #getType()} returns FlutterMutatorType.TRANSFORM.
     *
     * @return the matrix if the type is FlutterMutatorType.TRANSFORM; otherwise null.
     */
    public Matrix getMatrix() {
      return matrix;
    }

    /**
     * Get the opacity of the mutator if the {@link #getType()} returns FlutterMutatorType.OPACITY.
     *
     * @return the opacity of the mutator if the type is FlutterMutatorType.OPACITY; otherwise 1.
     */
    public float getOpacity() {
      return opacity;
    }
  }

  // Wire opcodes for the native-endian binary stream decoded by fromByteBuffer().
  // Must stay in sync with AndroidMutatorsMapper in C++.
  /* package */ static final int OP_TRANSFORM = 0;
  /* package */ static final int OP_CLIP_RECT = 1;
  /* package */ static final int OP_CLIP_RRECT = 2;
  /* package */ static final int OP_OPACITY = 3;
  /* package */ static final int OP_CLIP_PATH = 4;

  /* package */ static final int PATH_FILL_TYPE_NON_ZERO = 0;
  /* package */ static final int PATH_FILL_TYPE_EVEN_ODD = 1;

  /* package */ static final int PATH_VERB_MOVE = 0;
  /* package */ static final int PATH_VERB_LINE = 1;
  /* package */ static final int PATH_VERB_QUAD = 2;
  /* package */ static final int PATH_VERB_CONIC = 3;
  /* package */ static final int PATH_VERB_CUBIC = 4;
  /* package */ static final int PATH_VERB_CLOSE = 5;

  // Byte and element counts for validating ByteBuffer payloads before reads.
  private static final int BYTES_PER_INT = 4;
  private static final int BYTES_PER_FLOAT = 4;
  private static final int TRANSFORM_FLOAT_COUNT = 9;
  private static final int CLIP_RECT_FLOAT_COUNT = 4;
  private static final int CLIP_RRECT_RADII_COUNT = 8;
  private static final int CLIP_RRECT_FLOAT_COUNT = CLIP_RECT_FLOAT_COUNT + CLIP_RRECT_RADII_COUNT;
  private static final int PATH_MOVE_FLOAT_COUNT = 2;
  private static final int PATH_LINE_FLOAT_COUNT = 2;
  private static final int PATH_QUAD_FLOAT_COUNT = 4;
  private static final int PATH_CONIC_FLOAT_COUNT = 5;
  private static final int PATH_CUBIC_FLOAT_COUNT = 6;

  private @NonNull List<FlutterMutator> mutators;

  private List<Path> finalClippingPaths;
  private Matrix finalMatrix;
  private float finalOpacity;

  /** Initialize the mutator stack. */
  public FlutterMutatorsStack() {
    this.mutators = new ArrayList<FlutterMutator>();
    finalMatrix = new Matrix();
    finalClippingPaths = new ArrayList<Path>();
    finalOpacity = 1.f;
  }

  /**
   * Decodes a batch-encoded {@link ByteBuffer} of platform view mutators (in native byte order)
   * into a {@link FlutterMutatorsStack} in a single JNI call.
   *
   * <p>The buffer is consumed synchronously from its current position to its limit via a slice; the
   * caller's buffer position and byte order are not modified, and no reference to {@code buffer} is
   * retained after this method returns.
   *
   * @throws IllegalArgumentException if the buffer is truncated, contains an unknown opcode, fill
   *     type, or path verb, or encodes a conic verb on Android API levels below 34.
   */
  @NonNull
  public static FlutterMutatorsStack fromByteBuffer(@NonNull ByteBuffer buffer) {
    final FlutterMutatorsStack stack = new FlutterMutatorsStack();
    final ByteBuffer view = buffer.slice().order(ByteOrder.nativeOrder());
    while (view.hasRemaining()) {
      requireRemaining(view, BYTES_PER_INT, "mutator opcode");
      final int opcode = view.getInt();
      switch (opcode) {
        case OP_TRANSFORM:
          requireRemaining(view, TRANSFORM_FLOAT_COUNT * BYTES_PER_FLOAT, "transform matrix");
          final float[] matrix = new float[TRANSFORM_FLOAT_COUNT];
          for (int i = 0; i < TRANSFORM_FLOAT_COUNT; i++) {
            matrix[i] = view.getFloat();
          }
          stack.pushTransform(matrix);
          break;
        case OP_CLIP_RECT:
          requireRemaining(view, CLIP_RECT_FLOAT_COUNT * BYTES_PER_FLOAT, "clip rect");
          stack.pushClipRect(view.getFloat(), view.getFloat(), view.getFloat(), view.getFloat());
          break;
        case OP_CLIP_RRECT:
          requireRemaining(view, CLIP_RRECT_FLOAT_COUNT * BYTES_PER_FLOAT, "clip rrect");
          final float left = view.getFloat();
          final float top = view.getFloat();
          final float right = view.getFloat();
          final float bottom = view.getFloat();
          final float[] radiis = new float[CLIP_RRECT_RADII_COUNT];
          for (int i = 0; i < CLIP_RRECT_RADII_COUNT; i++) {
            radiis[i] = view.getFloat();
          }
          stack.pushClipRRect(left, top, right, bottom, radiis);
          break;
        case OP_OPACITY:
          requireRemaining(view, BYTES_PER_FLOAT, "opacity");
          stack.pushOpacity(view.getFloat());
          break;
        case OP_CLIP_PATH:
          stack.pushClipPath(decodePath(view));
          break;
        default:
          throw new IllegalArgumentException("Unknown mutator opcode: " + opcode);
      }
    }
    return stack;
  }

  private static void requireRemaining(
      @NonNull ByteBuffer view, int requiredBytes, @NonNull String label) {
    if (view.remaining() < requiredBytes) {
      throw new IllegalArgumentException(
          "Truncated mutators buffer while reading "
              + label
              + ": needed "
              + requiredBytes
              + " bytes, had "
              + view.remaining());
    }
  }

  @NonNull
  private static Path decodePath(@NonNull ByteBuffer view) {
    requireRemaining(view, 2 * BYTES_PER_INT, "clip path header");
    final int fillType = view.getInt();
    final int verbCount = view.getInt();
    if (verbCount < 0) {
      throw new IllegalArgumentException("Negative path verb count: " + verbCount);
    }

    final Path path = new Path();
    switch (fillType) {
      case PATH_FILL_TYPE_NON_ZERO:
        path.setFillType(Path.FillType.WINDING);
        break;
      case PATH_FILL_TYPE_EVEN_ODD:
        path.setFillType(Path.FillType.EVEN_ODD);
        break;
      default:
        throw new IllegalArgumentException("Unknown path fill type: " + fillType);
    }

    for (int i = 0; i < verbCount; i++) {
      requireRemaining(view, BYTES_PER_INT, "path verb");
      final int verb = view.getInt();
      switch (verb) {
        case PATH_VERB_MOVE:
          requireRemaining(view, PATH_MOVE_FLOAT_COUNT * BYTES_PER_FLOAT, "moveTo");
          path.moveTo(view.getFloat(), view.getFloat());
          break;
        case PATH_VERB_LINE:
          requireRemaining(view, PATH_LINE_FLOAT_COUNT * BYTES_PER_FLOAT, "lineTo");
          path.lineTo(view.getFloat(), view.getFloat());
          break;
        case PATH_VERB_QUAD:
          requireRemaining(view, PATH_QUAD_FLOAT_COUNT * BYTES_PER_FLOAT, "quadTo");
          path.quadTo(view.getFloat(), view.getFloat(), view.getFloat(), view.getFloat());
          break;
        case PATH_VERB_CONIC:
          requireRemaining(view, PATH_CONIC_FLOAT_COUNT * BYTES_PER_FLOAT, "conicTo");
          if (Build.VERSION.SDK_INT < API_LEVELS.API_34) {
            throw new IllegalArgumentException(
                "Conic path verbs require Android API 34+ (current SDK_INT="
                    + Build.VERSION.SDK_INT
                    + ")");
          }
          path.conicTo(
              view.getFloat(), view.getFloat(), view.getFloat(), view.getFloat(), view.getFloat());
          break;
        case PATH_VERB_CUBIC:
          requireRemaining(view, PATH_CUBIC_FLOAT_COUNT * BYTES_PER_FLOAT, "cubicTo");
          path.cubicTo(
              view.getFloat(),
              view.getFloat(),
              view.getFloat(),
              view.getFloat(),
              view.getFloat(),
              view.getFloat());
          break;
        case PATH_VERB_CLOSE:
          path.close();
          break;
        default:
          throw new IllegalArgumentException("Unknown path verb: " + verb);
      }
    }
    return path;
  }

  /**
   * Push a transform {@link FlutterMutatorsStack.FlutterMutator} to the stack.
   *
   * @param values the transform matrix to be pushed to the stack. The array matches how a {@link
   *     android.graphics.Matrix} is constructed.
   */
  public void pushTransform(float[] values) {
    Matrix matrix = new Matrix();
    matrix.setValues(values);
    FlutterMutator mutator = new FlutterMutator(matrix);
    mutators.add(mutator);
    finalMatrix.preConcat(mutator.getMatrix());
  }

  /**
   * Push a clipRect {@link FlutterMutatorsStack.FlutterMutator} to the stack.
   *
   * <p>The bounds are in (fractional) physical pixels. Rounding them to whole pixels here would
   * shrink the clip by up to a pixel, which shows up as a sliver of Flutter content along the right
   * and bottom edges of the clipped platform view. See
   * https://github.com/flutter/flutter/issues/189834.
   */
  public void pushClipRect(float left, float top, float right, float bottom) {
    RectF rect = new RectF(left, top, right, bottom);
    FlutterMutator mutator = new FlutterMutator(rect);
    mutators.add(mutator);
    Path path = new Path();
    path.addRect(rect, Path.Direction.CCW);
    path.transform(finalMatrix);
    finalClippingPaths.add(path);
  }

  /**
   * Push a clipRRect {@link FlutterMutatorsStack.FlutterMutator} to the stack.
   *
   * @param left left offset of the rrect.
   * @param top top offset of the rrect.
   * @param right right position of the rrect.
   * @param bottom bottom position of the rrect.
   * @param radiis the radiis of the rrect. It must be size of 8, including an x and y for each
   *     corner.
   */
  public void pushClipRRect(float left, float top, float right, float bottom, float[] radiis) {
    RectF rect = new RectF(left, top, right, bottom);
    FlutterMutator mutator = new FlutterMutator(rect, radiis);
    mutators.add(mutator);
    Path path = new Path();
    path.addRoundRect(rect, radiis, Path.Direction.CCW);
    path.transform(finalMatrix);
    finalClippingPaths.add(path);
  }

  /**
   * Push an opacity {@link FlutterMutatorsStack.FlutterMutator} to the stack.
   *
   * @param opacity the opacity value to be pushed to the stack.
   */
  public void pushOpacity(float opacity) {
    FlutterMutator mutator = new FlutterMutator(opacity);
    mutators.add(mutator);
    finalOpacity *= opacity;
  }

  /**
   * Push a clipPath {@link FlutterMutatorsStack.FlutterMutator} to the stack.
   *
   * @param path the path to be clipped.
   */
  public void pushClipPath(Path path) {
    FlutterMutator mutator = new FlutterMutator(path);
    mutators.add(mutator);
    path.transform(finalMatrix);
    finalClippingPaths.add(path);
  }

  /**
   * Get a list of all the raw mutators. The 0 index of the returned list is the top of the stack.
   */
  public List<FlutterMutator> getMutators() {
    return mutators;
  }

  /**
   * Get a list of all the clipping operations. All the clipping operations -- whether it is clip
   * rect, clip rrect, or clip path -- are converted into Paths. The paths are also transformed with
   * the matrix that up to their stack positions. For example: If the stack looks like (from top to
   * bottom): TransA -&gt; ClipA -&gt; TransB -&gt; ClipB, the final paths will look like
   * [TransA*ClipA, TransA*TransB*ClipB].
   *
   * <p>Clipping this list to the parent canvas of a view results the final clipping path.
   */
  public List<Path> getFinalClippingPaths() {
    return finalClippingPaths;
  }

  /**
   * Returns the final matrix. Apply this matrix to the canvas of a view results the final
   * transformation of the view.
   */
  public Matrix getFinalMatrix() {
    return finalMatrix;
  }

  /**
   * Returns the final opacity. The value must be between 0 and 1, inclusive, or behavior will be
   * undefined.
   */
  public float getFinalOpacity() {
    return finalOpacity;
  }
}
