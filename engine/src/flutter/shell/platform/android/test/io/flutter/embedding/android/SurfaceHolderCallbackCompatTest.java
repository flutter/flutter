// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.android;

import static org.junit.Assert.assertEquals;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;

import android.os.Looper;
import android.view.SurfaceHolder;
import io.flutter.Build.API_LEVELS;
import io.flutter.embedding.engine.renderer.FlutterRenderer;
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.Shadows;
import org.robolectric.annotation.Config;

@RunWith(RobolectricTestRunner.class)
public class SurfaceHolderCallbackCompatTest {

  @Test
  @Config(minSdk = API_LEVELS.FLUTTER_MIN, maxSdk = API_LEVELS.API_25)
  public void onAttachToRendererShouldRemoveListenerBelowApi26() {
    FlutterSurfaceView fakeSurfaceView = mock(FlutterSurfaceView.class);
    FlutterRenderer fakeFlutterRenderer = mock(FlutterRenderer.class);
    SurfaceHolderCallbackCompat test =
        new SurfaceHolderCallbackCompat(null, fakeSurfaceView, fakeFlutterRenderer);
    test.onAttachToRenderer(null);
    verify(fakeFlutterRenderer, times(1)).removeIsDisplayingFlutterUiListener(test.alphaCallback);
  }

  @Test
  @Config(minSdk = API_LEVELS.API_26)
  public void onAttachToRendererShouldNotRemoveListenerApi26OrAbove() {
    FlutterSurfaceView fakeSurfaceView = mock(FlutterSurfaceView.class);
    FlutterRenderer fakeFlutterRenderer = mock(FlutterRenderer.class);
    SurfaceHolderCallbackCompat test =
        new SurfaceHolderCallbackCompat(null, fakeSurfaceView, fakeFlutterRenderer);
    test.onAttachToRenderer(null);
    verify(fakeFlutterRenderer, never()).removeIsDisplayingFlutterUiListener(test.alphaCallback);
  }

  @Test
  @Config(minSdk = API_LEVELS.FLUTTER_MIN, maxSdk = API_LEVELS.API_25)
  public void onResumeShouldAddListenerBelowApi26() {
    FlutterSurfaceView fakeSurfaceView = mock(FlutterSurfaceView.class);
    FlutterRenderer fakeFlutterRenderer = mock(FlutterRenderer.class);
    SurfaceHolderCallbackCompat test =
        new SurfaceHolderCallbackCompat(null, fakeSurfaceView, fakeFlutterRenderer);
    test.onResume();
    verify(fakeFlutterRenderer, times(1)).addIsDisplayingFlutterUiListener(test.alphaCallback);
  }

  @Test
  @Config(minSdk = API_LEVELS.API_26)
  public void onResumeShouldAddListenerOnApi26OrAbove() {
    FlutterSurfaceView fakeSurfaceView = mock(FlutterSurfaceView.class);
    FlutterRenderer fakeFlutterRenderer = mock(FlutterRenderer.class);
    SurfaceHolderCallbackCompat test =
        new SurfaceHolderCallbackCompat(null, fakeSurfaceView, fakeFlutterRenderer);
    test.onResume();
    verify(fakeFlutterRenderer, never()).addIsDisplayingFlutterUiListener(test.alphaCallback);
  }

  @Test
  @Config(minSdk = API_LEVELS.FLUTTER_MIN, maxSdk = API_LEVELS.API_25)
  public void onDetachFromRendererShouldRemoveListenerAndSetAlphaBelowApi26() {
    FlutterSurfaceView fakeSurfaceView = mock(FlutterSurfaceView.class);
    FlutterRenderer fakeFlutterRenderer = mock(FlutterRenderer.class);
    SurfaceHolderCallbackCompat test =
        new SurfaceHolderCallbackCompat(null, fakeSurfaceView, fakeFlutterRenderer);
    test.onDetachFromRenderer();
    verify(fakeFlutterRenderer, times(1)).removeIsDisplayingFlutterUiListener(test.alphaCallback);
    verify(fakeSurfaceView, times(2)).setAlpha(0.0f);
  }

  @Test
  @Config(minSdk = API_LEVELS.API_26)
  public void onDetachFromRendererShouldNotRemoveListenerOnApi26OrAbove() {
    FlutterSurfaceView fakeSurfaceView = mock(FlutterSurfaceView.class);
    FlutterRenderer fakeFlutterRenderer = mock(FlutterRenderer.class);
    SurfaceHolderCallbackCompat test =
        new SurfaceHolderCallbackCompat(null, fakeSurfaceView, fakeFlutterRenderer);
    test.onDetachFromRenderer();
    verify(fakeFlutterRenderer, never()).removeIsDisplayingFlutterUiListener(test.alphaCallback);
  }

  @Test
  @Config(minSdk = API_LEVELS.FLUTTER_MIN, maxSdk = API_LEVELS.API_25)
  public void alphaCallbackShouldSetAlphaOnSurfaceViewBelowApi26() {
    FlutterSurfaceView fakeSurfaceView = mock(FlutterSurfaceView.class);
    FlutterRenderer fakeFlutterRenderer = mock(FlutterRenderer.class);
    SurfaceHolderCallbackCompat test =
        new SurfaceHolderCallbackCompat(null, fakeSurfaceView, fakeFlutterRenderer);
    test.alphaCallback.onFlutterUiDisplayed();
    verify(fakeSurfaceView, times(1)).setAlpha(0.0f);
    verify(fakeSurfaceView, times(1)).setAlpha(1.0f);
    verify(fakeFlutterRenderer, times(1)).removeIsDisplayingFlutterUiListener(test.alphaCallback);
  }

  @Test
  @Config(minSdk = API_LEVELS.FLUTTER_MIN)
  public void testSurfaceHolderCallbackPassesThroughToInnerCallback() {
    FlutterSurfaceView fakeSurfaceView = mock(FlutterSurfaceView.class);
    FlutterRenderer fakeFlutterRenderer = mock(FlutterRenderer.class);
    SurfaceHolder.Callback innerCallback = mock(SurfaceHolder.Callback.class);
    SurfaceHolderCallbackCompat test =
        new SurfaceHolderCallbackCompat(innerCallback, fakeSurfaceView, fakeFlutterRenderer);
    test.surfaceCreated(null);
    verify(innerCallback, times(1)).surfaceCreated(null);
    test.surfaceChanged(null, 0, 0, 0);
    verify(innerCallback, times(1)).surfaceChanged(null, 0, 0, 0);
    test.surfaceDestroyed(null);
    verify(innerCallback, times(1)).surfaceDestroyed(null);
  }

  @Test
  @Config(minSdk = API_LEVELS.API_26)
  public void surfaceRedrawNeededAsyncRunsFinishDrawingImmediatelyWithoutRenderer() {
    FlutterSurfaceView fakeSurfaceView = mock(FlutterSurfaceView.class);
    SurfaceHolderCallbackCompat test =
        new SurfaceHolderCallbackCompat(null, fakeSurfaceView, null);
    AtomicInteger finishDrawingCount = new AtomicInteger();

    test.surfaceRedrawNeededAsync(null, finishDrawingCount::incrementAndGet);

    assertEquals(1, finishDrawingCount.get());
  }

  @Test
  @Config(minSdk = API_LEVELS.API_26)
  public void surfaceRedrawNeededAsyncRunsFinishDrawingOnFlutterUiDisplayed() {
    FlutterSurfaceView fakeSurfaceView = mock(FlutterSurfaceView.class);
    FlutterRenderer fakeFlutterRenderer = mock(FlutterRenderer.class);
    SurfaceHolderCallbackCompat test =
        new SurfaceHolderCallbackCompat(null, fakeSurfaceView, fakeFlutterRenderer);
    AtomicInteger finishDrawingCount = new AtomicInteger();

    test.surfaceRedrawNeededAsync(null, finishDrawingCount::incrementAndGet);

    ArgumentCaptor<FlutterUiDisplayListener> listenerCaptor =
        ArgumentCaptor.forClass(FlutterUiDisplayListener.class);
    verify(fakeFlutterRenderer).addIsDisplayingFlutterUiListener(listenerCaptor.capture());
    assertEquals(0, finishDrawingCount.get());

    listenerCaptor.getValue().onFlutterUiDisplayed();

    assertEquals(1, finishDrawingCount.get());
    verify(fakeFlutterRenderer)
        .removeIsDisplayingFlutterUiListener(listenerCaptor.getValue());

    // The pending timeout must not run finishDrawing a second time.
    Shadows.shadowOf(Looper.getMainLooper())
        .idleFor(
            SurfaceHolderCallbackCompat.REDRAW_COMPLETION_TIMEOUT_MILLIS + 1,
            TimeUnit.MILLISECONDS);
    assertEquals(1, finishDrawingCount.get());
  }

  @Test
  @Config(minSdk = API_LEVELS.API_26)
  public void surfaceRedrawNeededAsyncRunsFinishDrawingAfterTimeout() {
    FlutterSurfaceView fakeSurfaceView = mock(FlutterSurfaceView.class);
    FlutterRenderer fakeFlutterRenderer = mock(FlutterRenderer.class);
    SurfaceHolderCallbackCompat test =
        new SurfaceHolderCallbackCompat(null, fakeSurfaceView, fakeFlutterRenderer);
    AtomicInteger finishDrawingCount = new AtomicInteger();

    test.surfaceRedrawNeededAsync(null, finishDrawingCount::incrementAndGet);

    ArgumentCaptor<FlutterUiDisplayListener> listenerCaptor =
        ArgumentCaptor.forClass(FlutterUiDisplayListener.class);
    verify(fakeFlutterRenderer).addIsDisplayingFlutterUiListener(listenerCaptor.capture());
    assertEquals(0, finishDrawingCount.get());

    Shadows.shadowOf(Looper.getMainLooper())
        .idleFor(
            SurfaceHolderCallbackCompat.REDRAW_COMPLETION_TIMEOUT_MILLIS + 1,
            TimeUnit.MILLISECONDS);

    assertEquals(1, finishDrawingCount.get());
    verify(fakeFlutterRenderer)
        .removeIsDisplayingFlutterUiListener(listenerCaptor.getValue());

    // A late onFlutterUiDisplayed must not run finishDrawing a second time.
    listenerCaptor.getValue().onFlutterUiDisplayed();
    assertEquals(1, finishDrawingCount.get());
  }

  @Test
  @Config(minSdk = API_LEVELS.API_26)
  public void surfaceRedrawNeededAsyncCompletesEachRequestExactlyOnce() {
    FlutterSurfaceView fakeSurfaceView = mock(FlutterSurfaceView.class);
    FlutterRenderer fakeFlutterRenderer = mock(FlutterRenderer.class);
    SurfaceHolderCallbackCompat test =
        new SurfaceHolderCallbackCompat(null, fakeSurfaceView, fakeFlutterRenderer);
    AtomicInteger firstCount = new AtomicInteger();
    AtomicInteger secondCount = new AtomicInteger();

    test.surfaceRedrawNeededAsync(null, firstCount::incrementAndGet);
    test.surfaceRedrawNeededAsync(null, secondCount::incrementAndGet);

    ArgumentCaptor<FlutterUiDisplayListener> listenerCaptor =
        ArgumentCaptor.forClass(FlutterUiDisplayListener.class);
    verify(fakeFlutterRenderer, times(2))
        .addIsDisplayingFlutterUiListener(listenerCaptor.capture());

    listenerCaptor.getAllValues().get(0).onFlutterUiDisplayed();
    Shadows.shadowOf(Looper.getMainLooper())
        .idleFor(
            SurfaceHolderCallbackCompat.REDRAW_COMPLETION_TIMEOUT_MILLIS + 1,
            TimeUnit.MILLISECONDS);

    assertEquals(1, firstCount.get());
    assertEquals(1, secondCount.get());
  }

  @Test
  @Config(minSdk = API_LEVELS.API_26)
  public void surfaceRedrawNeededAsyncDoesNotRunFinishDrawingBeforeTimeoutOrDisplay() {
    FlutterSurfaceView fakeSurfaceView = mock(FlutterSurfaceView.class);
    FlutterRenderer fakeFlutterRenderer = mock(FlutterRenderer.class);
    SurfaceHolderCallbackCompat test =
        new SurfaceHolderCallbackCompat(null, fakeSurfaceView, fakeFlutterRenderer);
    AtomicInteger finishDrawingCount = new AtomicInteger();

    test.surfaceRedrawNeededAsync(null, finishDrawingCount::incrementAndGet);

    Shadows.shadowOf(Looper.getMainLooper())
        .idleFor(
            SurfaceHolderCallbackCompat.REDRAW_COMPLETION_TIMEOUT_MILLIS - 1,
            TimeUnit.MILLISECONDS);

    assertEquals(0, finishDrawingCount.get());
    verify(fakeFlutterRenderer, never()).removeIsDisplayingFlutterUiListener(any());
  }
}
