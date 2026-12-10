// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.engine.mutatorsstack;

import static io.flutter.Build.API_LEVELS;
import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;

import android.graphics.Matrix;
import android.graphics.Path;
import android.graphics.RectF;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.annotation.Config;

@RunWith(AndroidJUnit4.class)
public class FlutterMutatorsStackTest {
  private static final float FLOAT_TOLERANCE = 1e-5f;

  @Test
  public void fromByteBuffer_emptyBufferReturnsEmptyStack() {
    final ByteBuffer buffer = ByteBuffer.allocateDirect(0).order(ByteOrder.nativeOrder());
    final FlutterMutatorsStack stack = FlutterMutatorsStack.fromByteBuffer(buffer);

    assertTrue(stack.getMutators().isEmpty());
    assertTrue(stack.getFinalClippingPaths().isEmpty());
    assertTrue(stack.getFinalMatrix().isIdentity());
    assertEquals(1.0f, stack.getFinalOpacity(), FLOAT_TOLERANCE);
  }

  @Test
  public void fromByteBuffer_decodesAllMutatorTypesAndPreservesCallerBufferState() {
    // 2-byte prefix to verify slice() honors position() and does not mutate it.
    final int prefixBytes = 2;
    // Allocate ample room for transform (40B) + clipRect (20B) + clipRRect (52B) +
    // opacity (8B) + clipPath header (12B) + 5 verbs (move 12B, line 12B, quad 20B,
    // cubic 28B, close 4B).
    final ByteBuffer buffer = ByteBuffer.allocateDirect(256).order(ByteOrder.BIG_ENDIAN);
    buffer.position(prefixBytes);

    final ByteBuffer writer = buffer.slice().order(ByteOrder.nativeOrder());
    // Transform: translate(2, 3)
    writer.putInt(FlutterMutatorsStack.OP_TRANSFORM);
    final float[] transformValues = new float[] {1f, 0f, 2f, 0f, 1f, 3f, 0f, 0f, 1f};
    for (float value : transformValues) {
      writer.putFloat(value);
    }

    // ClipRect(1, 2, 40, 50)
    writer.putInt(FlutterMutatorsStack.OP_CLIP_RECT);
    writer.putFloat(1f);
    writer.putFloat(2f);
    writer.putFloat(40f);
    writer.putFloat(50f);

    // ClipRRect(0, 0, 20, 20, r=4)
    writer.putInt(FlutterMutatorsStack.OP_CLIP_RRECT);
    writer.putFloat(0f);
    writer.putFloat(0f);
    writer.putFloat(20f);
    writer.putFloat(20f);
    for (int i = 0; i < 8; i++) {
      writer.putFloat(4f);
    }

    // Opacity(0.5f)
    writer.putInt(FlutterMutatorsStack.OP_OPACITY);
    writer.putFloat(0.5f);

    // ClipPath(EVEN_ODD, 5 verbs: move, line, quad, cubic, close)
    writer.putInt(FlutterMutatorsStack.OP_CLIP_PATH);
    writer.putInt(FlutterMutatorsStack.PATH_FILL_TYPE_EVEN_ODD);
    writer.putInt(5);
    writer.putInt(FlutterMutatorsStack.PATH_VERB_MOVE);
    writer.putFloat(0f);
    writer.putFloat(0f);
    writer.putInt(FlutterMutatorsStack.PATH_VERB_LINE);
    writer.putFloat(10f);
    writer.putFloat(5f);
    writer.putInt(FlutterMutatorsStack.PATH_VERB_QUAD);
    writer.putFloat(15f);
    writer.putFloat(0f);
    writer.putFloat(20f);
    writer.putFloat(10f);
    writer.putInt(FlutterMutatorsStack.PATH_VERB_CUBIC);
    writer.putFloat(25f);
    writer.putFloat(0f);
    writer.putFloat(30f);
    writer.putFloat(15f);
    writer.putFloat(40f);
    writer.putFloat(10f);
    writer.putInt(FlutterMutatorsStack.PATH_VERB_CLOSE);

    buffer.limit(prefixBytes + writer.position());

    final FlutterMutatorsStack decoded = FlutterMutatorsStack.fromByteBuffer(buffer);

    // Caller's position and byte order must remain unchanged.
    assertEquals(prefixBytes, buffer.position());
    assertEquals(ByteOrder.BIG_ENDIAN, buffer.order());

    assertEquals(5, decoded.getMutators().size());
    assertEquals(
        FlutterMutatorsStack.FlutterMutatorType.TRANSFORM, decoded.getMutators().get(0).getType());
    assertEquals(
        FlutterMutatorsStack.FlutterMutatorType.CLIP_RECT, decoded.getMutators().get(1).getType());
    assertEquals(
        FlutterMutatorsStack.FlutterMutatorType.CLIP_RRECT, decoded.getMutators().get(2).getType());
    assertEquals(
        FlutterMutatorsStack.FlutterMutatorType.OPACITY, decoded.getMutators().get(3).getType());
    assertEquals(
        FlutterMutatorsStack.FlutterMutatorType.CLIP_PATH, decoded.getMutators().get(4).getType());

    final float[] actualMatrix = new float[9];
    decoded.getFinalMatrix().getValues(actualMatrix);
    assertArrayEquals(transformValues, actualMatrix, FLOAT_TOLERANCE);

    assertEquals(new RectF(1f, 2f, 40f, 50f), decoded.getMutators().get(1).getRect());
    assertEquals(0.5f, decoded.getFinalOpacity(), FLOAT_TOLERANCE);
    assertEquals(3, decoded.getFinalClippingPaths().size());

    final Path decodedPath = decoded.getFinalClippingPaths().get(2);
    assertEquals(Path.FillType.EVEN_ODD, decodedPath.getFillType());

    // Compare bounds against building the exact same path and applying translate(2, 3).
    final Path expectedPath = new Path();
    expectedPath.setFillType(Path.FillType.EVEN_ODD);
    expectedPath.moveTo(0f, 0f);
    expectedPath.lineTo(10f, 5f);
    expectedPath.quadTo(15f, 0f, 20f, 10f);
    expectedPath.cubicTo(25f, 0f, 30f, 15f, 40f, 10f);
    expectedPath.close();
    final Matrix expectedMatrix = new Matrix();
    expectedMatrix.setValues(transformValues);
    expectedPath.transform(expectedMatrix);

    final RectF expectedBounds = new RectF();
    final RectF actualBounds = new RectF();
    expectedPath.computeBounds(expectedBounds, /*exact=*/ true);
    decodedPath.computeBounds(actualBounds, /*exact=*/ true);
    assertEquals(expectedBounds.left, actualBounds.left, FLOAT_TOLERANCE);
    assertEquals(expectedBounds.top, actualBounds.top, FLOAT_TOLERANCE);
    assertEquals(expectedBounds.right, actualBounds.right, FLOAT_TOLERANCE);
    assertEquals(expectedBounds.bottom, actualBounds.bottom, FLOAT_TOLERANCE);
  }

  @Test
  @Config(sdk = API_LEVELS.API_34)
  public void fromByteBuffer_decodesConicVerbOnApi34() {
    final ByteBuffer buffer = ByteBuffer.allocateDirect(64).order(ByteOrder.nativeOrder());
    buffer.putInt(FlutterMutatorsStack.OP_CLIP_PATH);
    buffer.putInt(FlutterMutatorsStack.PATH_FILL_TYPE_NON_ZERO);
    buffer.putInt(3);
    buffer.putInt(FlutterMutatorsStack.PATH_VERB_MOVE);
    buffer.putFloat(0f);
    buffer.putFloat(0f);
    buffer.putInt(FlutterMutatorsStack.PATH_VERB_CONIC);
    buffer.putFloat(10f);
    buffer.putFloat(20f);
    buffer.putFloat(20f);
    buffer.putFloat(0f);
    buffer.putFloat(0.707f);
    buffer.putInt(FlutterMutatorsStack.PATH_VERB_CLOSE);
    buffer.flip();

    final FlutterMutatorsStack stack = FlutterMutatorsStack.fromByteBuffer(buffer);
    assertEquals(1, stack.getFinalClippingPaths().size());
    assertEquals(Path.FillType.WINDING, stack.getFinalClippingPaths().get(0).getFillType());
  }

  @Test
  @Config(sdk = API_LEVELS.API_33)
  public void fromByteBuffer_rejectsConicVerbBelowApi34() {
    final ByteBuffer buffer = ByteBuffer.allocateDirect(64).order(ByteOrder.nativeOrder());
    buffer.putInt(FlutterMutatorsStack.OP_CLIP_PATH);
    buffer.putInt(FlutterMutatorsStack.PATH_FILL_TYPE_NON_ZERO);
    buffer.putInt(1);
    buffer.putInt(FlutterMutatorsStack.PATH_VERB_CONIC);
    buffer.putFloat(10f);
    buffer.putFloat(20f);
    buffer.putFloat(20f);
    buffer.putFloat(0f);
    buffer.putFloat(0.707f);
    buffer.flip();

    assertThrows(IllegalArgumentException.class, () -> FlutterMutatorsStack.fromByteBuffer(buffer));
  }

  @Test
  public void fromByteBuffer_rejectsMalformedBuffers() {
    // Unknown opcode.
    final ByteBuffer unknownOp = ByteBuffer.allocateDirect(4).order(ByteOrder.nativeOrder());
    unknownOp.putInt(99);
    unknownOp.flip();
    assertThrows(
        IllegalArgumentException.class, () -> FlutterMutatorsStack.fromByteBuffer(unknownOp));

    // Truncated transform payload (only 2 floats instead of 9).
    final ByteBuffer truncated = ByteBuffer.allocateDirect(12).order(ByteOrder.nativeOrder());
    truncated.putInt(FlutterMutatorsStack.OP_TRANSFORM);
    truncated.putFloat(1f);
    truncated.putFloat(2f);
    truncated.flip();
    assertThrows(
        IllegalArgumentException.class, () -> FlutterMutatorsStack.fromByteBuffer(truncated));

    // Negative path verb count.
    final ByteBuffer negativeVerbs = ByteBuffer.allocateDirect(12).order(ByteOrder.nativeOrder());
    negativeVerbs.putInt(FlutterMutatorsStack.OP_CLIP_PATH);
    negativeVerbs.putInt(FlutterMutatorsStack.PATH_FILL_TYPE_NON_ZERO);
    negativeVerbs.putInt(-1);
    negativeVerbs.flip();
    assertThrows(
        IllegalArgumentException.class, () -> FlutterMutatorsStack.fromByteBuffer(negativeVerbs));

    // Unknown path fill type.
    final ByteBuffer unknownFill = ByteBuffer.allocateDirect(12).order(ByteOrder.nativeOrder());
    unknownFill.putInt(FlutterMutatorsStack.OP_CLIP_PATH);
    unknownFill.putInt(42);
    unknownFill.putInt(0);
    unknownFill.flip();
    assertThrows(
        IllegalArgumentException.class, () -> FlutterMutatorsStack.fromByteBuffer(unknownFill));

    // Unknown path verb.
    final ByteBuffer unknownVerb = ByteBuffer.allocateDirect(16).order(ByteOrder.nativeOrder());
    unknownVerb.putInt(FlutterMutatorsStack.OP_CLIP_PATH);
    unknownVerb.putInt(FlutterMutatorsStack.PATH_FILL_TYPE_NON_ZERO);
    unknownVerb.putInt(1);
    unknownVerb.putInt(77);
    unknownVerb.flip();
    assertThrows(
        IllegalArgumentException.class, () -> FlutterMutatorsStack.fromByteBuffer(unknownVerb));
  }
}
