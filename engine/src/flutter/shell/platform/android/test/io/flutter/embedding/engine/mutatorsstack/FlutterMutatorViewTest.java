// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.engine.mutatorsstack;

import static android.view.View.OnFocusChangeListener;
import static junit.framework.TestCase.*;
import static org.mockito.Mockito.*;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Matrix;
import android.graphics.Paint;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.ViewTreeObserver;
import android.view.accessibility.AccessibilityEvent;
import android.widget.FrameLayout;
import androidx.annotation.Nullable;
import androidx.test.core.app.ApplicationProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.flutter.embedding.android.AndroidTouchProcessor;
import java.util.ArrayList;
import java.util.List;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.Implementation;
import org.robolectric.annotation.Implements;

@RunWith(AndroidJUnit4.class)
public class FlutterMutatorViewTest {
  private final Context ctx = ApplicationProvider.getApplicationContext();

  @Test
  public void canDragViews() {
    final AndroidTouchProcessor touchProcessor = mock(AndroidTouchProcessor.class);
    final FlutterMutatorView view = new FlutterMutatorView(ctx, 1.0f, touchProcessor);
    final FlutterMutatorsStack mutatorStack = mock(FlutterMutatorsStack.class);

    assertTrue(view.onInterceptTouchEvent(mock(MotionEvent.class)));

    {
      view.readyToDisplay(mutatorStack, /*left=*/ 1, /*top=*/ 2, /*width=*/ 0, /*height=*/ 0);
      view.layout(1, 2, 1, 2);
      view.onTouchEvent(MotionEvent.obtain(0, 0, MotionEvent.ACTION_DOWN, 0.0f, 0.0f, 0));
      final ArgumentCaptor<Matrix> matrixCaptor = ArgumentCaptor.forClass(Matrix.class);
      verify(touchProcessor).onTouchEvent(any(), matrixCaptor.capture());

      final Matrix screenMatrix = new Matrix();
      screenMatrix.postTranslate(1, 2);
      assertEquals(matrixCaptor.getValue(), screenMatrix);
    }

    reset(touchProcessor);

    {
      view.readyToDisplay(mutatorStack, /*left=*/ 3, /*top=*/ 4, /*width=*/ 0, /*height=*/ 0);
      view.layout(3, 4, 3, 4);
      view.onTouchEvent(MotionEvent.obtain(0, 0, MotionEvent.ACTION_MOVE, 0.0f, 0.0f, 0));
      final ArgumentCaptor<Matrix> matrixCaptor = ArgumentCaptor.forClass(Matrix.class);
      verify(touchProcessor).onTouchEvent(any(), matrixCaptor.capture());

      final Matrix screenMatrix = new Matrix();
      screenMatrix.postTranslate(3, 4);
      assertEquals(matrixCaptor.getValue(), screenMatrix);
    }

    reset(touchProcessor);

    {
      view.readyToDisplay(mutatorStack, /*left=*/ 5, /*top=*/ 6, /*width=*/ 0, /*height=*/ 0);
      view.layout(5, 6, 5, 6);
      view.onTouchEvent(MotionEvent.obtain(0, 0, MotionEvent.ACTION_MOVE, 0.0f, 0.0f, 0));
      final ArgumentCaptor<Matrix> matrixCaptor = ArgumentCaptor.forClass(Matrix.class);
      verify(touchProcessor).onTouchEvent(any(), matrixCaptor.capture());

      final Matrix screenMatrix = new Matrix();
      screenMatrix.postTranslate(5, 6);
      assertEquals(matrixCaptor.getValue(), screenMatrix);
    }

    reset(touchProcessor);

    {
      view.readyToDisplay(mutatorStack, /*left=*/ 7, /*top=*/ 8, /*width=*/ 0, /*height=*/ 0);
      view.layout(7, 8, 7, 8);
      view.onTouchEvent(MotionEvent.obtain(0, 0, MotionEvent.ACTION_DOWN, 0.0f, 0.0f, 0));
      final ArgumentCaptor<Matrix> matrixCaptor = ArgumentCaptor.forClass(Matrix.class);
      verify(touchProcessor).onTouchEvent(any(), matrixCaptor.capture());

      final Matrix screenMatrix = new Matrix();
      screenMatrix.postTranslate(7, 8);
      assertEquals(matrixCaptor.getValue(), screenMatrix);
    }
  }

  @Test
  public void focusChangeListener_hasFocus() {
    final ViewTreeObserver viewTreeObserver = mock(ViewTreeObserver.class);
    when(viewTreeObserver.isAlive()).thenReturn(true);

    final FlutterMutatorView view =
        new FlutterMutatorView(ctx) {
          @Override
          public ViewTreeObserver getViewTreeObserver() {
            return viewTreeObserver;
          }

          @Override
          public boolean hasFocus() {
            return true;
          }
        };

    final OnFocusChangeListener focusListener = mock(OnFocusChangeListener.class);
    view.setOnDescendantFocusChangeListener(focusListener);

    final ArgumentCaptor<ViewTreeObserver.OnGlobalFocusChangeListener> focusListenerCaptor =
        ArgumentCaptor.forClass(ViewTreeObserver.OnGlobalFocusChangeListener.class);
    verify(viewTreeObserver).addOnGlobalFocusChangeListener(focusListenerCaptor.capture());

    focusListenerCaptor.getValue().onGlobalFocusChanged(null, null);
    verify(focusListener).onFocusChange(view, true);
  }

  @Test
  public void focusChangeListener_doesNotHaveFocus() {
    final ViewTreeObserver viewTreeObserver = mock(ViewTreeObserver.class);
    when(viewTreeObserver.isAlive()).thenReturn(true);

    final FlutterMutatorView view =
        new FlutterMutatorView(ctx) {
          @Override
          public ViewTreeObserver getViewTreeObserver() {
            return viewTreeObserver;
          }

          @Override
          public boolean hasFocus() {
            return false;
          }
        };

    final OnFocusChangeListener focusListener = mock(OnFocusChangeListener.class);
    view.setOnDescendantFocusChangeListener(focusListener);

    final ArgumentCaptor<ViewTreeObserver.OnGlobalFocusChangeListener> focusListenerCaptor =
        ArgumentCaptor.forClass(ViewTreeObserver.OnGlobalFocusChangeListener.class);
    verify(viewTreeObserver).addOnGlobalFocusChangeListener(focusListenerCaptor.capture());

    focusListenerCaptor.getValue().onGlobalFocusChanged(null, null);
    verify(focusListener).onFocusChange(view, false);
  }

  @Test
  public void focusChangeListener_viewTreeObserverIsAliveFalseDoesNotThrow() {
    final FlutterMutatorView view =
        new FlutterMutatorView(ctx) {
          @Override
          public ViewTreeObserver getViewTreeObserver() {
            final ViewTreeObserver viewTreeObserver = mock(ViewTreeObserver.class);
            when(viewTreeObserver.isAlive()).thenReturn(false);
            return viewTreeObserver;
          }
        };
    view.setOnDescendantFocusChangeListener(mock(OnFocusChangeListener.class));
  }

  @Test
  public void setOnDescendantFocusChangeListener_keepsSingleListener() {
    final ViewTreeObserver viewTreeObserver = mock(ViewTreeObserver.class);
    when(viewTreeObserver.isAlive()).thenReturn(true);

    final FlutterMutatorView view =
        new FlutterMutatorView(ctx) {
          @Override
          public ViewTreeObserver getViewTreeObserver() {
            return viewTreeObserver;
          }
        };

    assertNull(view.activeFocusListener);

    view.setOnDescendantFocusChangeListener(mock(OnFocusChangeListener.class));
    assertNotNull(view.activeFocusListener);

    final ViewTreeObserver.OnGlobalFocusChangeListener activeFocusListener =
        view.activeFocusListener;

    view.setOnDescendantFocusChangeListener(mock(OnFocusChangeListener.class));
    assertNotNull(view.activeFocusListener);

    verify(viewTreeObserver, times(1)).removeOnGlobalFocusChangeListener(activeFocusListener);
  }

  @Test
  public void unsetOnDescendantFocusChangeListener_removesActiveListener() {
    final ViewTreeObserver viewTreeObserver = mock(ViewTreeObserver.class);
    when(viewTreeObserver.isAlive()).thenReturn(true);

    final FlutterMutatorView view =
        new FlutterMutatorView(ctx) {
          @Override
          public ViewTreeObserver getViewTreeObserver() {
            return viewTreeObserver;
          }
        };

    assertNull(view.activeFocusListener);

    view.setOnDescendantFocusChangeListener(mock(OnFocusChangeListener.class));
    assertNotNull(view.activeFocusListener);

    final ViewTreeObserver.OnGlobalFocusChangeListener activeFocusListener =
        view.activeFocusListener;

    view.unsetOnDescendantFocusChangeListener();
    assertNull(view.activeFocusListener);

    view.unsetOnDescendantFocusChangeListener();
    verify(viewTreeObserver, times(1)).removeOnGlobalFocusChangeListener(activeFocusListener);
  }

  @Test
  @Config(
      shadows = {
        ShadowViewGroup.class,
      })
  public void ignoreAccessibilityEvents() {
    final FlutterMutatorView wrapperView = new FlutterMutatorView(ctx);

    final View embeddedView = mock(View.class);
    wrapperView.addView(embeddedView);

    when(embeddedView.getImportantForAccessibility())
        .thenReturn(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
    final boolean eventSent =
        wrapperView.requestSendAccessibilityEvent(embeddedView, mock(AccessibilityEvent.class));
    assertFalse(eventSent);
  }

  @Test
  public void onTouchEvent_delegatesToGestureTrackerAndRequestsUnbufferedOnMove() {
    final AndroidTouchProcessor touchProcessor = mock(AndroidTouchProcessor.class);
    final MotionEvent[] lastRequestedEvent = new MotionEvent[1];
    final FlutterMutatorView view =
        new FlutterMutatorView(ctx, 1.0f, touchProcessor) {
          @Override
          void requestUnbuffered(MotionEvent event) {
            lastRequestedEvent[0] = event;
          }
        };

    // Before Flutter wins the arena: touches are buffered.
    final MotionEvent downEvent =
        MotionEvent.obtain(100, 100, MotionEvent.ACTION_DOWN, 0.0f, 0.0f, 0);
    view.onTouchEvent(downEvent);
    assertTrue(view.isGestureActive());
    assertEquals(100, view.getCurrentDownTime());
    assertNull(lastRequestedEvent[0]);

    // Matching gestureId sets flutterWonGesture.
    view.onFlutterWonGesture(100);
    assertTrue(view.getFlutterWonGesture());

    // Subsequent move event triggers unbuffered dispatch.
    final MotionEvent moveEvent =
        MotionEvent.obtain(100, 101, MotionEvent.ACTION_MOVE, 10.0f, 10.0f, 0);
    view.onTouchEvent(moveEvent);
    assertEquals(moveEvent, lastRequestedEvent[0]);
    assertFalse(view.getFlutterWonGesture());
  }

  @Test
  public void opacityUpdatesAlphaWithoutChangingLayerType() {
    final List<Float> alphaCalls = new ArrayList<>();
    final List<Integer> layerTypeCalls = new ArrayList<>();
    final FlutterMutatorView view = newRecordingView(alphaCalls, layerTypeCalls);

    assertEquals(1.0f, view.getAlpha());
    assertEquals(View.LAYER_TYPE_NONE, view.getLayerType());

    // Initial opaque display does not call setAlpha or setLayerType.
    view.readyToDisplay(stackWithOpacity(1.0f), 0, 0, 100, 100);
    view.draw(new Canvas());
    assertEquals(1.0f, view.getAlpha());
    assertEquals(View.LAYER_TYPE_NONE, view.getLayerType());
    assertTrue(alphaCalls.isEmpty());
    assertTrue(layerTypeCalls.isEmpty());

    // Translucent opacity updates View alpha in readyToDisplay, not draw, without changing layer
    // type.
    view.readyToDisplay(stackWithOpacity(0.5f), 0, 0, 100, 100);
    assertEquals(0.5f, view.getAlpha());
    assertEquals(View.LAYER_TYPE_NONE, view.getLayerType());
    assertEquals(1, alphaCalls.size());
    assertEquals(0.5f, alphaCalls.get(0));
    assertTrue(layerTypeCalls.isEmpty());
    view.draw(new Canvas());
    assertEquals(1, alphaCalls.size());
    assertTrue(layerTypeCalls.isEmpty());

    // Repeating the same translucent opacity does not trigger redundant setAlpha calls.
    view.readyToDisplay(stackWithOpacity(0.5f), 0, 0, 100, 100);
    assertEquals(0.5f, view.getAlpha());
    assertEquals(1, alphaCalls.size());

    // Changing to another translucent opacity updates View alpha.
    view.readyToDisplay(stackWithOpacity(0.25f), 0, 0, 100, 100);
    assertEquals(0.25f, view.getAlpha());
    assertEquals(2, alphaCalls.size());
    assertEquals(0.25f, alphaCalls.get(1));

    // Returning to full opacity restores alpha to 1.0f while remaining at LAYER_TYPE_NONE.
    view.readyToDisplay(stackWithOpacity(1.0f), 0, 0, 100, 100);
    assertEquals(1.0f, view.getAlpha());
    assertEquals(View.LAYER_TYPE_NONE, view.getLayerType());
    assertEquals(3, alphaCalls.size());
    assertEquals(1.0f, alphaCalls.get(2));
    view.draw(new Canvas());
    assertEquals(3, alphaCalls.size());
    assertTrue(layerTypeCalls.isEmpty());

    // Staying at full opacity does not call setAlpha again.
    view.readyToDisplay(stackWithOpacity(1.0f), 0, 0, 100, 100);
    assertEquals(1.0f, view.getAlpha());
    assertEquals(3, alphaCalls.size());

    // Subsequent fade-out and restore cycle works cleanly.
    view.readyToDisplay(stackWithOpacity(0.5f), 0, 0, 100, 100);
    assertEquals(0.5f, view.getAlpha());
    assertEquals(4, alphaCalls.size());
    assertEquals(0.5f, alphaCalls.get(3));

    view.readyToDisplay(stackWithOpacity(1.0f), 0, 0, 100, 100);
    assertEquals(1.0f, view.getAlpha());
    assertEquals(5, alphaCalls.size());
    assertEquals(1.0f, alphaCalls.get(4));
    assertEquals(View.LAYER_TYPE_NONE, view.getLayerType());
    assertTrue(layerTypeCalls.isEmpty());
  }

  @Test
  public void opacityZeroAndOutOfRangeValuesAreClamped() {
    final List<Float> alphaCalls = new ArrayList<>();
    final List<Integer> layerTypeCalls = new ArrayList<>();
    final FlutterMutatorView view = newRecordingView(alphaCalls, layerTypeCalls);

    view.readyToDisplay(stackWithOpacity(0.0f), 0, 0, 100, 100);
    assertEquals(0.0f, view.getAlpha());
    assertEquals(1, alphaCalls.size());
    assertEquals(0.0f, alphaCalls.get(0));

    // Negative opacity clamps to 0.0f (no redundant call).
    view.readyToDisplay(stackWithOpacity(-0.5f), 0, 0, 100, 100);
    assertEquals(0.0f, view.getAlpha());
    assertEquals(1, alphaCalls.size());

    // Opacity > 1.0 clamps to 1.0f.
    view.readyToDisplay(stackWithOpacity(1.5f), 0, 0, 100, 100);
    assertEquals(1.0f, view.getAlpha());
    assertEquals(2, alphaCalls.size());
    assertEquals(1.0f, alphaCalls.get(1));

    // Positive infinity clamps to 1.0f (no redundant call).
    view.readyToDisplay(stackWithOpacity(Float.POSITIVE_INFINITY), 0, 0, 100, 100);
    assertEquals(1.0f, view.getAlpha());
    assertEquals(2, alphaCalls.size());

    // Negative zero normalizes to +0.0f.
    view.readyToDisplay(stackWithOpacity(-0.0f), 0, 0, 100, 100);
    assertEquals(0.0f, view.getAlpha());
    assertEquals(3, alphaCalls.size());
    assertEquals(0.0f, alphaCalls.get(2));

    // Reset to 1.0f before verifying NaN transitions to 0.0f.
    view.readyToDisplay(stackWithOpacity(1.0f), 0, 0, 100, 100);
    assertEquals(1.0f, view.getAlpha());
    assertEquals(4, alphaCalls.size());

    // NaN clamps to 0.0f and does not repeatedly call setAlpha on subsequent frames.
    view.readyToDisplay(stackWithOpacity(Float.NaN), 0, 0, 100, 100);
    assertEquals(0.0f, view.getAlpha());
    assertEquals(5, alphaCalls.size());
    assertEquals(0.0f, alphaCalls.get(4));

    view.readyToDisplay(stackWithOpacity(Float.NaN), 0, 0, 100, 100);
    assertEquals(0.0f, view.getAlpha());
    assertEquals(5, alphaCalls.size());

    // Negative infinity clamps to 0.0f (no redundant call).
    view.readyToDisplay(stackWithOpacity(Float.NEGATIVE_INFINITY), 0, 0, 100, 100);
    assertEquals(0.0f, view.getAlpha());
    assertEquals(5, alphaCalls.size());

    assertEquals(View.LAYER_TYPE_NONE, view.getLayerType());
    assertTrue(layerTypeCalls.isEmpty());
  }

  @Test
  public void externalAlphaChangeIsReconciledOnNextFrame() {
    final FlutterMutatorView view = new FlutterMutatorView(ctx);

    view.readyToDisplay(stackWithOpacity(0.5f), 0, 0, 100, 100);
    assertEquals(0.5f, view.getAlpha());

    // Simulate external alpha change.
    view.setAlpha(1.0f);
    assertEquals(1.0f, view.getAlpha());

    // Next frame at the same opacity restores 0.5f.
    view.readyToDisplay(stackWithOpacity(0.5f), 0, 0, 100, 100);
    assertEquals(0.5f, view.getAlpha());
    assertEquals(View.LAYER_TYPE_NONE, view.getLayerType());
  }

  @Test
  public void readyToDisplay_doesNotApplyOpacityWhenDisabled() {
    final List<Float> alphaCalls = new ArrayList<>();
    final List<Integer> layerTypeCalls = new ArrayList<>();
    final FlutterMutatorView view = newRecordingView(alphaCalls, layerTypeCalls);
    // Arbitrary non-zero layout bounds to confirm layout parameters still update.
    final int left = 4;
    final int top = 8;
    final int width = 100;
    final int height = 120;
    final float defaultOpaqueAlpha = 1.0f;
    final float translucentAlpha = 0.3f;
    final float ignoredAlpha = 0.8f;

    view.readyToDisplay(
        stackWithOpacity(translucentAlpha), left, top, width, height, /*applyOpacity=*/ false);
    view.draw(new Canvas());
    assertEquals(defaultOpaqueAlpha, view.getAlpha());
    assertTrue(alphaCalls.isEmpty());
    assertTrue(layerTypeCalls.isEmpty());
    assertEquals(View.LAYER_TYPE_NONE, view.getLayerType());
    assertFalse(view.willNotDraw());
    final FrameLayout.LayoutParams params = (FrameLayout.LayoutParams) view.getLayoutParams();
    assertEquals(left, params.leftMargin);
    assertEquals(top, params.topMargin);
    assertEquals(width, params.width);
    assertEquals(height, params.height);

    // Zero alpha is also skipped when applyOpacity is false.
    view.readyToDisplay(stackWithOpacity(0.0f), left, top, width, height, /*applyOpacity=*/ false);
    view.draw(new Canvas());
    assertEquals(defaultOpaqueAlpha, view.getAlpha());
    assertTrue(alphaCalls.isEmpty());
    assertTrue(layerTypeCalls.isEmpty());

    // Enabling applyOpacity applies the stack opacity without touching layer type.
    view.readyToDisplay(
        stackWithOpacity(translucentAlpha), left, top, width, height, /*applyOpacity=*/ true);
    assertEquals(translucentAlpha, view.getAlpha());
    assertEquals(1, alphaCalls.size());
    assertEquals(translucentAlpha, alphaCalls.get(0));
    assertTrue(layerTypeCalls.isEmpty());

    // Disabling applyOpacity again leaves the existing alpha unchanged.
    view.readyToDisplay(
        stackWithOpacity(ignoredAlpha), left, top, width, height, /*applyOpacity=*/ false);
    assertEquals(translucentAlpha, view.getAlpha());
    assertEquals(1, alphaCalls.size());
    assertTrue(layerTypeCalls.isEmpty());
    assertEquals(View.LAYER_TYPE_NONE, view.getLayerType());
  }

  private FlutterMutatorView newRecordingView(
      List<Float> alphaCalls, List<Integer> layerTypeCalls) {
    return new FlutterMutatorView(ctx) {
      @Override
      public void setAlpha(float alpha) {
        alphaCalls.add(alpha);
        super.setAlpha(alpha);
      }

      @Override
      public void setLayerType(int layerType, @Nullable Paint paint) {
        layerTypeCalls.add(layerType);
        super.setLayerType(layerType, paint);
      }
    };
  }

  private static FlutterMutatorsStack stackWithOpacity(float opacity) {
    final FlutterMutatorsStack stack = new FlutterMutatorsStack();
    if (opacity != 1.0f) {
      stack.pushOpacity(opacity);
    }
    return stack;
  }

  @Implements(ViewGroup.class)
  public static class ShadowViewGroup extends org.robolectric.shadows.ShadowViewGroup {
    @Implementation
    protected boolean requestSendAccessibilityEvent(View child, AccessibilityEvent event) {
      return true;
    }
  }

  @Implements(FrameLayout.class)
  public static class ShadowFrameLayout
      extends io.flutter.plugin.platform.PlatformViewWrapperTest.ShadowViewGroup {}
}
