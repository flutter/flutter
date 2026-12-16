// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugin.platform;

import static org.junit.Assert.*;
import static org.mockito.ArgumentMatchers.*;
import static org.mockito.Mockito.*;
import static org.robolectric.shadows.ShadowLooper.shadowMainLooper;

import android.app.Presentation;
import android.content.Context;
import android.content.MutableContextWrapper;
import android.content.res.AssetManager;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.SurfaceTexture;
import android.media.Image;
import android.os.Build;
import android.util.SparseArray;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.view.ViewParent;
import android.widget.FrameLayout;
import android.widget.FrameLayout.LayoutParams;
import androidx.annotation.NonNull;
import androidx.test.core.app.ApplicationProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.flutter.embedding.android.FlutterImageView;
import io.flutter.embedding.android.FlutterSurfaceView;
import io.flutter.embedding.android.FlutterView;
import io.flutter.embedding.android.MotionEventTracker;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterJNI;
import io.flutter.embedding.engine.FlutterOverlaySurface;
import io.flutter.embedding.engine.dart.DartExecutor;
import io.flutter.embedding.engine.mutatorsstack.FlutterMutatorView;
import io.flutter.embedding.engine.mutatorsstack.FlutterMutatorsStack;
import io.flutter.embedding.engine.renderer.FlutterRenderer;
import io.flutter.embedding.engine.systemchannels.AccessibilityChannel;
import io.flutter.embedding.engine.systemchannels.MouseCursorChannel;
import io.flutter.embedding.engine.systemchannels.PlatformViewCreationRequest;
import io.flutter.embedding.engine.systemchannels.PlatformViewTouch;
import io.flutter.embedding.engine.systemchannels.ScribeChannel;
import io.flutter.embedding.engine.systemchannels.SettingsChannel;
import io.flutter.embedding.engine.systemchannels.TextInputChannel;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.StandardMessageCodec;
import io.flutter.plugin.common.StandardMethodCodec;
import io.flutter.plugin.localization.LocalizationPlugin;
import io.flutter.view.TextureRegistry;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.junit.Ignore;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.mockito.InOrder;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.Implementation;
import org.robolectric.annotation.Implements;
import org.robolectric.shadows.ShadowDialog;
import org.robolectric.shadows.ShadowSurfaceView;

@RunWith(AndroidJUnit4.class)
public class PlatformViewsControllerTest {
  // An implementation of PlatformView that counts invocations of its lifecycle callbacks.
  class CountingPlatformView implements PlatformView {
    static final String VIEW_TYPE_ID = "CountingPlatformView";
    private View view;

    public CountingPlatformView(Context context) {
      view = new SurfaceView(context);
    }

    public int disposeCalls = 0;
    public int attachCalls = 0;
    public int detachCalls = 0;

    @Override
    public void dispose() {
      // We have been removed from the view hierarchy before the call to dispose.
      assertNull(view.getParent());
      disposeCalls++;
    }

    @Override
    public View getView() {
      return view;
    }

    @Override
    public void onFlutterViewAttached(View flutterView) {
      attachCalls++;
    }

    @Override
    public void onFlutterViewDetached() {
      detachCalls++;
    }
  }

  @Test
  @Config(
      shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class},
      minSdk = 35)
  public void itRemovesPlatformViewBeforeDisposeIsCalled() {
    PlatformViewsController platformViewsController = new PlatformViewsController();
    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);
    // Get the platform view registry.
    PlatformViewRegistry registry = platformViewsController.getRegistry();

    // Register a factory for our platform view.
    registry.registerViewFactory(
        CountingPlatformView.VIEW_TYPE_ID,
        new PlatformViewFactory(StandardMessageCodec.INSTANCE) {
          @Override
          public PlatformView create(Context context, int viewId, Object args) {
            return new CountingPlatformView(context);
          }
        });

    // Create the platform view.
    int viewId = 0;
    final PlatformViewCreationRequest request =
        new PlatformViewCreationRequest(
            viewId,
            CountingPlatformView.VIEW_TYPE_ID,
            0,
            0,
            128,
            128,
            View.LAYOUT_DIRECTION_LTR,
            null);
    PlatformView pView = platformViewsController.createPlatformView(request, true);
    assertTrue(pView instanceof CountingPlatformView);
    CountingPlatformView cpv = (CountingPlatformView) pView;
    platformViewsController.configureForTextureLayerComposition(pView, request);
    verify(platformViewsController.textureRegistry, times(1))
        .createSurfaceProducer(TextureRegistry.SurfaceLifecycle.manual);
    assertEquals(0, cpv.disposeCalls);
    platformViewsController.disposePlatformView(viewId);
    assertEquals(1, cpv.disposeCalls);
  }

  @Test
  @Config(
      shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class},
      minSdk = 29,
      maxSdk = 34)
  public void itPassesSurfaceLifecycleResetInBackgroundLeqApi34() {
    PlatformViewsController platformViewsController = new PlatformViewsController();
    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);
    // Get the platform view registry.
    PlatformViewRegistry registry = platformViewsController.getRegistry();

    // Register a factory for our platform view.
    registry.registerViewFactory(
        CountingPlatformView.VIEW_TYPE_ID,
        new PlatformViewFactory(StandardMessageCodec.INSTANCE) {
          @Override
          public PlatformView create(Context context, int viewId, Object args) {
            return new CountingPlatformView(context);
          }
        });

    // Create the platform view.
    int viewId = 0;
    final PlatformViewCreationRequest request =
        new PlatformViewCreationRequest(
            viewId,
            CountingPlatformView.VIEW_TYPE_ID,
            0,
            0,
            128,
            128,
            View.LAYOUT_DIRECTION_LTR,
            null);
    PlatformView pView = platformViewsController.createPlatformView(request, true);
    assertTrue(pView instanceof CountingPlatformView);
    CountingPlatformView cpv = (CountingPlatformView) pView;
    platformViewsController.configureForTextureLayerComposition(pView, request);
    verify(platformViewsController.textureRegistry, times(1))
        .createSurfaceProducer(TextureRegistry.SurfaceLifecycle.resetInBackground);
  }

  @Test
  @Config(
      shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class},
      sdk = 29)
  public void itUsesPlatformViewSurfaceProducerOfFlutterRenderer() {
    PlatformViewsController platformViewsController = new PlatformViewsController();
    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);
    FlutterRenderer renderer = spy(new FlutterRenderer(jni));
    doReturn(mock(TextureRegistry.SurfaceProducer.class))
        .when(renderer)
        .createPlatformViewSurfaceProducer(any());
    platformViewsController.textureRegistry = renderer;

    PlatformViewRegistry registry = platformViewsController.getRegistry();
    registry.registerViewFactory(
        CountingPlatformView.VIEW_TYPE_ID,
        new PlatformViewFactory(StandardMessageCodec.INSTANCE) {
          @Override
          public PlatformView create(Context context, int viewId, Object args) {
            return new CountingPlatformView(context);
          }
        });

    final PlatformViewCreationRequest request =
        new PlatformViewCreationRequest(
            0, CountingPlatformView.VIEW_TYPE_ID, 0, 0, 128, 128, View.LAYOUT_DIRECTION_LTR, null);
    PlatformView pView = platformViewsController.createPlatformView(request, true);
    platformViewsController.configureForTextureLayerComposition(pView, request);

    // Platform views must not get the HardwareBuffer defect fallback meant for plugins.
    verify(renderer, times(1))
        .createPlatformViewSurfaceProducer(TextureRegistry.SurfaceLifecycle.resetInBackground);
    verify(renderer, never()).createSurfaceProducer(any());
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void itNotifiesPlatformViewsOfEngineAttachmentAndDetachment() {
    PlatformViewsController platformViewsController = new PlatformViewsController();
    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);
    // Get the platform view registry.
    PlatformViewRegistry registry = platformViewsController.getRegistry();

    // Register a factory for our platform view.
    registry.registerViewFactory(
        CountingPlatformView.VIEW_TYPE_ID,
        new PlatformViewFactory(StandardMessageCodec.INSTANCE) {
          @Override
          public PlatformView create(Context context, int viewId, Object args) {
            return new CountingPlatformView(context);
          }
        });

    // Create the platform view.
    int viewId = 0;
    final PlatformViewCreationRequest request =
        new PlatformViewCreationRequest(
            viewId,
            CountingPlatformView.VIEW_TYPE_ID,
            0,
            0,
            128,
            128,
            View.LAYOUT_DIRECTION_LTR,
            null);
    PlatformView pView = platformViewsController.createPlatformView(request, true);
    assertTrue(pView instanceof CountingPlatformView);
    CountingPlatformView cpv = (CountingPlatformView) pView;
    assertEquals(1, cpv.attachCalls);
    assertEquals(0, cpv.detachCalls);
    assertEquals(0, cpv.disposeCalls);
    platformViewsController.detachFromView();
    assertEquals(1, cpv.attachCalls);
    assertEquals(1, cpv.detachCalls);
    assertEquals(0, cpv.disposeCalls);
    platformViewsController.disposePlatformView(viewId);
  }

  @Ignore
  @Test
  public void itCancelsOldPresentationOnResize() {
    // Setup test structure.
    // Create a fake View that represents the View that renders a Flutter UI.
    View fakeFlutterView = new View(ApplicationProvider.getApplicationContext());

    // Create fake VirtualDisplayControllers. This requires internal knowledge of
    // PlatformViewsController. We know that all PlatformViewsController does is
    // forward view attachment/detachment calls to it's VirtualDisplayControllers.
    //
    // TODO(mattcarroll): once PlatformViewsController is refactored into testable
    // pieces, remove this test and avoid verifying private behavior.
    VirtualDisplayController fakeVdController1 = mock(VirtualDisplayController.class);

    SingleViewPresentation presentation = fakeVdController1.presentation;

    fakeVdController1.resize(10, 10, null);

    assertNotSame(fakeVdController1.presentation, presentation);
    assertFalse(presentation.isShowing());
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void virtualDisplay_handlesResizeResponseWithoutContext() {
    final int platformViewId = 0;
    FlutterView fakeFlutterView = new FlutterView(ApplicationProvider.getApplicationContext());
    VirtualDisplayController fakeVdController = mock(VirtualDisplayController.class);
    PlatformViewsController platformViewsController = new PlatformViewsController();
    platformViewsController.vdControllers.put(platformViewId, fakeVdController);

    platformViewsController.attachToView(fakeFlutterView);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    resize(jni, platformViewsController, platformViewId, 10.0, 20.0);

    ArgumentCaptor<Runnable> resizeCallbackCaptor = ArgumentCaptor.forClass(Runnable.class);
    verify(fakeVdController, times(1)).resize(anyInt(), anyInt(), resizeCallbackCaptor.capture());

    // Simulate a detach call before the resize completes.
    platformViewsController.detach();

    // Trigger the callback to ensure that it doesn't crash.
    resizeCallbackCaptor.getValue().run();
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void virtualDisplay_ensureDisposeVirtualDisplayController() {
    final int platformViewId = 0;
    FlutterView fakeFlutterView = new FlutterView(ApplicationProvider.getApplicationContext());
    VirtualDisplayController fakeVdController = mock(VirtualDisplayController.class);
    PlatformViewsController platformViewsController = new PlatformViewsController();
    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);
    platformViewsController.attachToView(fakeFlutterView);

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    Context context = ApplicationProvider.getApplicationContext();
    View androidView = new View(context);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);
    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);

    platformViewsController.vdControllers.put(platformViewId, fakeVdController);

    // Simulate dispose call from the framework.
    disposePlatformView(jni, platformViewsController, platformViewId);

    // Ensure VirtualDisplayController.dispose() is called
    verify(fakeVdController, times(1)).dispose();
  }

  @Test
  public void itUsesActionEventTypeFromFrameworkEventForVirtualDisplays() {
    MotionEventTracker motionEventTracker = MotionEventTracker.getInstance();
    PlatformViewsController platformViewsController = new PlatformViewsController();

    MotionEvent original =
        MotionEvent.obtain(
            100, // downTime
            100, // eventTime
            1, // action
            0, // x
            0, // y
            0 // metaState
            );

    // track an event that will later get passed to us from framework
    MotionEventTracker.MotionEventId motionEventId = motionEventTracker.track(original);

    PlatformViewTouch frameWorkTouch =
        new PlatformViewTouch(
            0, // viewId
            original.getDownTime(),
            original.getEventTime(),
            2, // action
            1, // pointerCount
            Arrays.asList(Arrays.asList(0, 0)), // pointer properties
            Arrays.asList(Arrays.asList(0., 1., 2., 3., 4., 5., 6., 7., 8.)), // pointer coords
            original.getMetaState(),
            original.getButtonState(),
            original.getXPrecision(),
            original.getYPrecision(),
            original.getDeviceId(),
            original.getEdgeFlags(),
            original.getSource(),
            original.getFlags(),
            motionEventId.getId());

    MotionEvent resolvedEvent =
        platformViewsController.toMotionEvent(
            1, // density
            frameWorkTouch,
            true // usingVirtualDisplays
            );

    assertEquals(resolvedEvent.getAction(), frameWorkTouch.action);
    assertNotEquals(resolvedEvent.getAction(), original.getAction());
  }

  @Test
  public void itUsesActionEventTypeFromFrameworkEventAsActionChanged() {
    MotionEventTracker motionEventTracker = MotionEventTracker.getInstance();
    PlatformViewsController platformViewsController = new PlatformViewsController();

    MotionEvent original =
        MotionEvent.obtain(
            10, // downTime
            10, // eventTime
            261, // action
            0, // x
            0, // y
            0 // metaState
            );

    MotionEventTracker.MotionEventId motionEventId = motionEventTracker.track(original);

    PlatformViewTouch frameWorkTouch =
        new PlatformViewTouch(
            0, // viewId
            original.getDownTime(),
            original.getEventTime(),
            0, // action
            1, // pointerCount
            Arrays.asList(Arrays.asList(0, 0)), // pointer properties
            Arrays.asList(Arrays.asList(0., 1., 2., 3., 4., 5., 6., 7., 8.)), // pointer coords
            original.getMetaState(),
            original.getButtonState(),
            original.getXPrecision(),
            original.getYPrecision(),
            original.getDeviceId(),
            original.getEdgeFlags(),
            original.getSource(),
            original.getFlags(),
            motionEventId.getId());
    MotionEvent resolvedEvent =
        platformViewsController.toMotionEvent(
            1, // density
            frameWorkTouch,
            false // usingVirtualDisplays
            );
    assertEquals(frameWorkTouch.action, resolvedEvent.getAction());
    assertNotEquals(original.getAction(), resolvedEvent.getAction());
  }

  private MotionEvent makePlatformViewTouchAndInvokeToMotionEvent(
      PlatformViewsController platformViewsController,
      MotionEventTracker motionEventTracker,
      MotionEvent original,
      boolean usingVirtualDisplays) {
    MotionEventTracker.MotionEventId motionEventId = motionEventTracker.track(original);

    // Construct a PlatformViewTouch.rawPointerPropertiesList by doing the inverse of
    // PlatformViewsController.parsePointerPropertiesList.
    List<List<Integer>> pointerProperties =
        Arrays.asList(Arrays.asList(original.getPointerId(0), original.getToolType(0)));
    // Construct a PlatformViewTouch.rawPointerCoords by doing the inverse of
    // PlatformViewsController.parsePointerCoordsList.
    List<List<Double>> pointerCoordinates =
        Arrays.asList(
            Arrays.asList(
                (double) original.getOrientation(),
                (double) original.getPressure(),
                (double) original.getSize(),
                (double) original.getToolMajor(),
                (double) original.getToolMinor(),
                (double) original.getTouchMajor(),
                (double) original.getTouchMinor(),
                (double) original.getX(),
                (double) original.getY()));
    // Make a platform view touch from the motion event.
    PlatformViewTouch frameWorkTouchNonVd =
        new PlatformViewTouch(
            0, // viewId
            original.getDownTime(),
            original.getEventTime(),
            original.getAction(),
            1, // pointerCount
            pointerProperties, // pointer properties
            pointerCoordinates, // pointer coords
            original.getMetaState(),
            original.getButtonState(),
            original.getXPrecision(),
            original.getYPrecision(),
            original.getDeviceId(),
            original.getEdgeFlags(),
            original.getSource(),
            original.getFlags(),
            motionEventId.getId());

    return platformViewsController.toMotionEvent(
        1, // density
        frameWorkTouchNonVd,
        usingVirtualDisplays);
  }

  @Test
  public void toMotionEvent_returnsSameCoordsForVdAndNonVd() {
    MotionEventTracker motionEventTracker = MotionEventTracker.getInstance();
    PlatformViewsController platformViewsController = new PlatformViewsController();

    MotionEvent original =
        MotionEvent.obtain(
            10, // downTime
            10, // eventTime
            261, // action
            1, // x
            1, // y
            0 // metaState
            );

    MotionEvent resolvedNonVdEvent =
        makePlatformViewTouchAndInvokeToMotionEvent(
            platformViewsController, motionEventTracker, original, false);

    MotionEvent resolvedVdEvent =
        makePlatformViewTouchAndInvokeToMotionEvent(
            platformViewsController, motionEventTracker, original, true);

    assertEquals(resolvedVdEvent.getEventTime(), resolvedNonVdEvent.getEventTime());
    assertEquals(resolvedVdEvent.getX(), resolvedNonVdEvent.getX(), 0.001f);
    assertEquals(resolvedVdEvent.getY(), resolvedNonVdEvent.getY(), 0.001f);
  }

  @Test
  public void toMotionEvent_handlesPointerCountMatch() {
    // This test verifies that when pointer counts match between original and framework events,
    // the original event is reused (preserving verifiable input flag).
    MotionEventTracker motionEventTracker = MotionEventTracker.getInstance();
    PlatformViewsController platformViewsController = new PlatformViewsController();

    // Original event at position (100, 100) with 1 pointer
    MotionEvent original =
        MotionEvent.obtain(
            10, // downTime
            10, // eventTime
            MotionEvent.ACTION_DOWN,
            100, // x
            100, // y
            0 // metaState
            );

    MotionEventTracker.MotionEventId motionEventId = motionEventTracker.track(original);

    // Framework event with same pointer count (1)
    List<List<Integer>> pointerProperties =
        Arrays.asList(Arrays.asList(original.getPointerId(0), original.getToolType(0)));
    List<List<Double>> pointerCoords =
        Arrays.asList(
            Arrays.asList(
                (double) original.getOrientation(),
                (double) original.getPressure(),
                (double) original.getSize(),
                (double) original.getToolMajor(),
                (double) original.getToolMinor(),
                (double) original.getTouchMajor(),
                (double) original.getTouchMinor(),
                110.0, // x - slightly offset
                110.0 // y - slightly offset
                ));

    PlatformViewTouch touch =
        new PlatformViewTouch(
            0, // viewId
            original.getDownTime(),
            original.getEventTime(),
            original.getAction(),
            1, // pointerCount - matches original
            pointerProperties,
            pointerCoords,
            original.getMetaState(),
            original.getButtonState(),
            original.getXPrecision(),
            original.getYPrecision(),
            original.getDeviceId(),
            original.getEdgeFlags(),
            original.getSource(),
            original.getFlags(),
            motionEventId.getId());

    MotionEvent resolvedEvent =
        platformViewsController.toMotionEvent(
            1, // density
            touch,
            false // usingVirtualDisplays
            );

    // Verify the resolved event uses the offset coordinates
    assertEquals(110.0f, resolvedEvent.getX(), 0.001f);
    assertEquals(110.0f, resolvedEvent.getY(), 0.001f);

    // Verify other properties are preserved
    assertEquals(original.getDownTime(), resolvedEvent.getDownTime());
    assertEquals(original.getEventTime(), resolvedEvent.getEventTime());
    assertEquals(original.getAction(), resolvedEvent.getAction());
  }

  @Test
  public void toMotionEvent_handlesPointerCountMismatch() {
    // This test verifies the fix for issue #169486 - gestures blocked after zoom.
    // When the original event has more pointers than the framework event (e.g., due to
    // filtering by gesture recognizers), we must reconstruct the event with the correct
    // pointer count.
    MotionEventTracker motionEventTracker = MotionEventTracker.getInstance();
    PlatformViewsController platformViewsController = new PlatformViewsController();

    // Original multi-touch event with 2 pointers (e.g., zoom gesture)
    MotionEvent.PointerProperties[] properties = new MotionEvent.PointerProperties[2];
    properties[0] = new MotionEvent.PointerProperties();
    properties[0].id = 0;
    properties[0].toolType = MotionEvent.TOOL_TYPE_FINGER;
    properties[1] = new MotionEvent.PointerProperties();
    properties[1].id = 1;
    properties[1].toolType = MotionEvent.TOOL_TYPE_FINGER;

    MotionEvent.PointerCoords[] coords = new MotionEvent.PointerCoords[2];
    coords[0] = new MotionEvent.PointerCoords();
    coords[0].x = 100;
    coords[0].y = 100;
    coords[1] = new MotionEvent.PointerCoords();
    coords[1].x = 200;
    coords[1].y = 200;

    MotionEvent original =
        MotionEvent.obtain(
            10, // downTime
            10, // eventTime
            MotionEvent.ACTION_MOVE,
            2, // pointerCount
            properties,
            coords,
            0, // metaState
            0, // buttonState
            1.0f, // xPrecision
            1.0f, // yPrecision
            0, // deviceId
            0, // edgeFlags
            0, // source
            0 // flags
            );

    MotionEventTracker.MotionEventId motionEventId = motionEventTracker.track(original);

    // Framework filtered event with only 1 pointer (filtered by SingleTouchContainer or similar)
    List<List<Integer>> frameworkPointerProperties =
        Arrays.asList(Arrays.asList(0, MotionEvent.TOOL_TYPE_FINGER));

    List<List<Double>> frameworkPointerCoords =
        Arrays.asList(Arrays.asList(0.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0, 100.0, 100.0));

    PlatformViewTouch touch =
        new PlatformViewTouch(
            0, // viewId
            original.getDownTime(),
            original.getEventTime(),
            original.getAction(),
            1, // pointerCount - mismatch! (original has 2)
            frameworkPointerProperties,
            frameworkPointerCoords,
            original.getMetaState(),
            original.getButtonState(),
            original.getXPrecision(),
            original.getYPrecision(),
            original.getDeviceId(),
            original.getEdgeFlags(),
            original.getSource(),
            original.getFlags(),
            motionEventId.getId());

    MotionEvent resolvedEvent =
        platformViewsController.toMotionEvent(
            1, // density
            touch,
            false // usingVirtualDisplays
            );

    // Verify that the resolved event uses the framework's pointer count
    assertEquals(1, resolvedEvent.getPointerCount());

    // Verify coordinates from framework are used
    assertEquals(100.0f, resolvedEvent.getX(0), 0.001f);
    assertEquals(100.0f, resolvedEvent.getY(0), 0.001f);

    // Verify other properties are preserved from the original event
    assertEquals(original.getDownTime(), resolvedEvent.getDownTime());
    assertEquals(original.getEventTime(), resolvedEvent.getEventTime());
    assertEquals(original.getAction(), resolvedEvent.getAction());
    assertEquals(original.getMetaState(), resolvedEvent.getMetaState());
  }

  @Test
  public void toMotionEvent_multiTouchWithPointerCountMismatch() {
    // Test that verifies multi-pointer framework events are handled correctly
    // even when the original event has a different pointer count.
    MotionEventTracker motionEventTracker = MotionEventTracker.getInstance();
    PlatformViewsController platformViewsController = new PlatformViewsController();

    // Original event with 3 pointers
    MotionEvent.PointerProperties[] properties = new MotionEvent.PointerProperties[3];
    properties[0] = new MotionEvent.PointerProperties();
    properties[0].id = 0;
    properties[0].toolType = MotionEvent.TOOL_TYPE_FINGER;
    properties[1] = new MotionEvent.PointerProperties();
    properties[1].id = 1;
    properties[1].toolType = MotionEvent.TOOL_TYPE_FINGER;
    properties[2] = new MotionEvent.PointerProperties();
    properties[2].id = 2;
    properties[2].toolType = MotionEvent.TOOL_TYPE_FINGER;

    MotionEvent.PointerCoords[] coords = new MotionEvent.PointerCoords[3];
    coords[0] = new MotionEvent.PointerCoords();
    coords[0].x = 100;
    coords[0].y = 100;
    coords[1] = new MotionEvent.PointerCoords();
    coords[1].x = 200;
    coords[1].y = 200;
    coords[2] = new MotionEvent.PointerCoords();
    coords[2].x = 300;
    coords[2].y = 300;

    MotionEvent original =
        MotionEvent.obtain(
            10, // downTime
            10, // eventTime
            MotionEvent.ACTION_MOVE,
            3, // pointerCount
            properties,
            coords,
            0, // metaState
            0, // buttonState
            1.0f, // xPrecision
            1.0f, // yPrecision
            0, // deviceId
            0, // edgeFlags
            0, // source
            0 // flags
            );

    MotionEventTracker.MotionEventId motionEventId = motionEventTracker.track(original);

    // Framework filtered to 2 pointers
    List<List<Integer>> frameworkPointerProperties =
        Arrays.asList(
            Arrays.asList(0, MotionEvent.TOOL_TYPE_FINGER),
            Arrays.asList(1, MotionEvent.TOOL_TYPE_FINGER));

    List<List<Double>> frameworkPointerCoords =
        Arrays.asList(
            Arrays.asList(0.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0, 50.0, 50.0), // pointer 0
            Arrays.asList(0.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0, 100.0, 100.0) // pointer 1
            );

    PlatformViewTouch touch =
        new PlatformViewTouch(
            0, // viewId
            original.getDownTime(),
            original.getEventTime(),
            original.getAction(),
            2, // pointerCount - mismatch! (original has 3)
            frameworkPointerProperties,
            frameworkPointerCoords,
            original.getMetaState(),
            original.getButtonState(),
            original.getXPrecision(),
            original.getYPrecision(),
            original.getDeviceId(),
            original.getEdgeFlags(),
            original.getSource(),
            original.getFlags(),
            motionEventId.getId());

    MotionEvent resolvedEvent =
        platformViewsController.toMotionEvent(
            1, // density
            touch,
            false // usingVirtualDisplays
            );

    // Verify both pointers use framework's pointer count and coordinates
    assertEquals(2, resolvedEvent.getPointerCount());
    assertEquals(50.0f, resolvedEvent.getX(0), 0.001f);
    assertEquals(50.0f, resolvedEvent.getY(0), 0.001f);
    assertEquals(100.0f, resolvedEvent.getX(1), 0.001f);
    assertEquals(100.0f, resolvedEvent.getY(1), 0.001f);
  }

  @Test
  public void toMotionEvent_handlesActionMismatch() {
    // This test verifies the fix for action mismatch after PR #178015.
    // When framework sends different action than original (e.g., ACTION_MOVE instead of
    // ACTION_POINTER_UP during multi-touch), we must reconstruct the event.
    MotionEventTracker motionEventTracker = MotionEventTracker.getInstance();
    PlatformViewsController platformViewsController = new PlatformViewsController();

    // Original multi-touch event with ACTION_POINTER_UP (action code 6)
    // This happens when second finger lifts during zoom gesture
    MotionEvent.PointerProperties[] properties = new MotionEvent.PointerProperties[2];
    properties[0] = new MotionEvent.PointerProperties();
    properties[0].id = 0;
    properties[0].toolType = MotionEvent.TOOL_TYPE_FINGER;
    properties[1] = new MotionEvent.PointerProperties();
    properties[1].id = 1;
    properties[1].toolType = MotionEvent.TOOL_TYPE_FINGER;

    MotionEvent.PointerCoords[] coords = new MotionEvent.PointerCoords[2];
    coords[0] = new MotionEvent.PointerCoords();
    coords[0].x = 100;
    coords[0].y = 100;
    coords[1] = new MotionEvent.PointerCoords();
    coords[1].x = 200;
    coords[1].y = 200;

    MotionEvent original =
        MotionEvent.obtain(
            10, // downTime
            10, // eventTime
            MotionEvent.ACTION_POINTER_UP, // action = 6
            2, // pointerCount
            properties,
            coords,
            0, // metaState
            0, // buttonState
            1.0f, // xPrecision
            1.0f, // yPrecision
            0, // deviceId
            0, // edgeFlags
            0, // source
            0 // flags
            );

    MotionEventTracker.MotionEventId motionEventId = motionEventTracker.track(original);

    // After PR #178015, framework sends ACTION_MOVE (2) instead of ACTION_POINTER_UP (6)
    // Pointer count matches (2), but action is different
    List<List<Integer>> frameworkPointerProperties =
        Arrays.asList(
            Arrays.asList(0, MotionEvent.TOOL_TYPE_FINGER),
            Arrays.asList(1, MotionEvent.TOOL_TYPE_FINGER));

    List<List<Double>> frameworkPointerCoords =
        Arrays.asList(
            Arrays.asList(0.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0, 100.0, 100.0),
            Arrays.asList(0.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0, 200.0, 200.0));

    PlatformViewTouch touch =
        new PlatformViewTouch(
            0, // viewId
            original.getDownTime(),
            original.getEventTime(),
            MotionEvent.ACTION_MOVE, // Framework sends ACTION_MOVE (2)
            2, // pointerCount - matches original!
            frameworkPointerProperties,
            frameworkPointerCoords,
            original.getMetaState(),
            original.getButtonState(),
            original.getXPrecision(),
            original.getYPrecision(),
            original.getDeviceId(),
            original.getEdgeFlags(),
            original.getSource(),
            original.getFlags(),
            motionEventId.getId());

    MotionEvent resolvedEvent =
        platformViewsController.toMotionEvent(
            1, // density
            touch,
            false // usingVirtualDisplays
            );

    // Verify that resolved event uses framework's action (ACTION_MOVE)
    // not original (ACTION_POINTER_UP)
    assertEquals(MotionEvent.ACTION_MOVE, resolvedEvent.getAction());
    assertNotEquals(original.getAction(), resolvedEvent.getAction());

    // Verify pointer count matches
    assertEquals(2, resolvedEvent.getPointerCount());

    // Verify coordinates are correct
    assertEquals(100.0f, resolvedEvent.getX(0), 0.001f);
    assertEquals(100.0f, resolvedEvent.getY(0), 0.001f);
    assertEquals(200.0f, resolvedEvent.getX(1), 0.001f);
    assertEquals(200.0f, resolvedEvent.getY(1), 0.001f);

    // Verify other properties preserved
    assertEquals(original.getDownTime(), resolvedEvent.getDownTime());
    assertEquals(original.getEventTime(), resolvedEvent.getEventTime());
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void getPlatformViewById_hybridComposition() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);

    assertTrue(platformViewsController.initializePlatformViewIfNeeded(platformViewId));

    View resultAndroidView = platformViewsController.getPlatformViewById(platformViewId);
    assertNotNull(resultAndroidView);
    assertEquals(resultAndroidView, androidView);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createPlatformViewMessage_initializesAndroidView() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);
    verify(viewFactory, times(1)).create(any(), eq(platformViewId), any());
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createPlatformViewMessage_wrapsContextForVirtualDisplay() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    ArgumentCaptor<Context> passedContext = ArgumentCaptor.forClass(Context.class);
    when(viewFactory.create(passedContext.capture(), eq(platformViewId), any()))
        .thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);
    assertTrue(passedContext.getValue() instanceof MutableContextWrapper);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createPlatformViewMessage_doesNotWrapContextForHybrid() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    ArgumentCaptor<Context> passedContext = ArgumentCaptor.forClass(Context.class);
    when(viewFactory.create(passedContext.capture(), eq(platformViewId), any()))
        .thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);
    assertFalse(passedContext.getValue() instanceof MutableContextWrapper);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createPlatformViewMessage_setsAndroidViewLayoutDirection() {
    PlatformViewsController platformViewsController = new PlatformViewsController();
    platformViewsController.setSoftwareRendering(true);

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);

    View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);
    verify(androidView, times(1)).setLayoutDirection(0);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createPlatformViewMessage_setsAndroidViewSize() {
    PlatformViewsController platformViewsController = new PlatformViewsController();
    platformViewsController.setSoftwareRendering(true);

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);

    View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);

    ArgumentCaptor<FrameLayout.LayoutParams> layoutParamsCaptor =
        ArgumentCaptor.forClass(FrameLayout.LayoutParams.class);
    verify(androidView, times(2)).setLayoutParams(layoutParamsCaptor.capture());

    List<FrameLayout.LayoutParams> capturedLayoutParams = layoutParamsCaptor.getAllValues();
    assertEquals(1, capturedLayoutParams.get(0).width);
    assertEquals(1, capturedLayoutParams.get(0).height);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createPlatformViewMessage_disablesAccessibility() {
    PlatformViewsController platformViewsController = new PlatformViewsController();
    platformViewsController.setSoftwareRendering(true);

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);

    View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);
    verify(androidView, times(1))
        .setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createPlatformViewMessage_throwsIfViewIsNull() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(null);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);
    assertEquals(1, ShadowFlutterJNI.getResponses().size());

    assertFalse(platformViewsController.initializePlatformViewIfNeeded(platformViewId));
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createHybridPlatformViewMessage_throwsIfViewIsNull() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(null);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);
    assertEquals(1, ShadowFlutterJNI.getResponses().size());

    assertFalse(platformViewsController.initializePlatformViewIfNeeded(platformViewId));
  }

  @Test
  @Config(
      shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class, ShadowPresentation.class})
  public void onDetachedFromJNI_clearsPlatformViewContext() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);

    SurfaceView pv = mock(SurfaceView.class);
    when(pv.getContext()).thenReturn(mock(MutableContextWrapper.class));
    when(pv.getLayoutParams()).thenReturn(new LayoutParams(1, 1));

    when(platformView.getView()).thenReturn(pv);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);

    assertFalse(platformViewsController.contextToEmbeddedView.isEmpty());
    platformViewsController.onDetachedFromJNI();
    assertTrue(platformViewsController.contextToEmbeddedView.isEmpty());
  }

  @Test
  @Config(
      shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class, ShadowPresentation.class})
  public void onPreEngineRestart_clearsPlatformViewContext() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);

    SurfaceView pv = mock(SurfaceView.class);
    when(pv.getContext()).thenReturn(mock(MutableContextWrapper.class));
    when(pv.getLayoutParams()).thenReturn(new LayoutParams(1, 1));

    when(platformView.getView()).thenReturn(pv);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);

    assertFalse(platformViewsController.contextToEmbeddedView.isEmpty());
    platformViewsController.onDetachedFromJNI();
    assertTrue(platformViewsController.contextToEmbeddedView.isEmpty());
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createPlatformViewMessage_throwsIfViewHasParent() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    View androidView = mock(View.class);
    when(androidView.getParent()).thenReturn(mock(ViewParent.class));
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);
    assertEquals(1, ShadowFlutterJNI.getResponses().size());

    assertThrows(
        IllegalStateException.class,
        () -> platformViewsController.initializePlatformViewIfNeeded(platformViewId));
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createHybridPlatformViewMessage_throwsIfViewHasParent() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    View androidView = mock(View.class);
    when(androidView.getParent()).thenReturn(mock(ViewParent.class));
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);
    assertEquals(1, ShadowFlutterJNI.getResponses().size());

    assertThrows(
        IllegalStateException.class,
        () -> platformViewsController.initializePlatformViewIfNeeded(platformViewId));
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void setPlatformViewDirection_throwIfPlatformViewNotFound() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    final View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    verify(androidView, never()).setLayoutDirection(anyInt());

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);
    assertEquals(1, ShadowFlutterJNI.getResponses().size());

    // Simulate set direction call from the framework.
    setLayoutDirection(jni, platformViewsController, platformViewId, 1);
    verify(androidView, times(1)).setLayoutDirection(1);

    // The limit value of reply message will be equal to 2 if the layout direction is set
    // successfully, otherwise it will be much more than 2 due to the reply message contains
    // an error message wrapped with exception detail information.
    assertEquals(2, ShadowFlutterJNI.getResponses().get(0).limit());
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void resizeAndroidView() {
    PlatformViewsController platformViewsController = new PlatformViewsController();
    platformViewsController.setSoftwareRendering(true);

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    final View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);

    reset(androidView);
    when(androidView.getLayoutParams()).thenReturn(new FrameLayout.LayoutParams(0, 0));

    // Simulate a resize call from the framework.
    resize(jni, platformViewsController, platformViewId, 10.0, 20.0);

    ArgumentCaptor<FrameLayout.LayoutParams> layoutParamsCaptor =
        ArgumentCaptor.forClass(FrameLayout.LayoutParams.class);
    verify(androidView, times(1)).setLayoutParams(layoutParamsCaptor.capture());

    assertEquals(10, layoutParamsCaptor.getValue().width);
    assertEquals(20, layoutParamsCaptor.getValue().height);
  }

  // Regression test for https://github.com/flutter/flutter/issues/189834.
  //
  // The buffer size reported back to the framework is used to size the texture the platform view
  // is drawn into. Rounding it to a whole logical pixel makes the texture up to half a logical
  // pixel narrower than the widget, leaving a line of Flutter content visible along the right and
  // bottom edges.
  @Test
  @Config(
      qualifiers = "420dpi",
      shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void resizeAndroidView_reportsFractionalBufferSize() {
    // 420dpi is a display density of 2.625, which does not evenly divide a 1080px wide screen.
    final double density = 2.625;
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    final View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);

    reset(androidView);
    when(androidView.getLayoutParams()).thenReturn(new FrameLayout.LayoutParams(0, 0));

    // A platform view that exactly covers a 1080x1080 region of the screen.
    final double logicalSize = 1080 / density;
    resize(jni, platformViewsController, platformViewId, logicalSize, logicalSize);

    // The render target is 1080 physical pixels, so the buffer is exactly logicalSize logical
    // pixels. Before this was reported as a double it came back as 411 rather than 411.42857.
    final Map<String, Object> bufferSize = lastResponse();
    assertEquals(logicalSize, (double) bufferSize.get("width"), 1e-9);
    assertEquals(logicalSize, (double) bufferSize.get("height"), 1e-9);
  }

  // The render target is only ever grown, never shrunk, so that a smooth keyboard animation does
  // not resize the texture on every frame. That means the buffer can be larger than the view, and
  // the framework needs to be told the real size: it sizes the texture with it and clips the
  // texture to the widget, rather than scaling the buffer down onto the widget.
  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void resizeAndroidView_reportsUnshrunkBufferSize() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    final View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);

    reset(androidView);
    when(androidView.getLayoutParams()).thenReturn(new FrameLayout.LayoutParams(0, 0));

    // Grow the view, which grows the render target to match.
    resize(jni, platformViewsController, platformViewId, 400.0, 400.0);
    assertEquals(400.0, (double) lastResponse().get("width"), 1e-9);

    // Shrinking the view leaves the render target alone, so the reported buffer stays at 400.
    resize(jni, platformViewsController, platformViewId, 200.0, 200.0);
    final Map<String, Object> bufferSize = lastResponse();
    assertEquals(400.0, (double) bufferSize.get("width"), 1e-9);
    assertEquals(400.0, (double) bufferSize.get("height"), 1e-9);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void disposeAndroidView_hybridComposition() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);

    Context context = ApplicationProvider.getApplicationContext();
    View androidView = new View(context);

    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);
    assertTrue(platformViewsController.initializePlatformViewIfNeeded(platformViewId));

    assertNotNull(androidView.getParent());
    assertTrue(androidView.getParent() instanceof FlutterMutatorView);

    // Simulate dispose call from the framework.
    disposePlatformView(jni, platformViewsController, platformViewId);
    assertNull(androidView.getParent());

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);
    assertTrue(platformViewsController.initializePlatformViewIfNeeded(platformViewId));

    assertNotNull(androidView.getParent());
    assertTrue(androidView.getParent() instanceof FlutterMutatorView);
    verify(platformView, times(1)).dispose();
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void disposeNullAndroidView() {
    PlatformViewsController platformViewsController = new PlatformViewsController();

    int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);

    View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    // Simulate create call from the framework.
    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);
    assertTrue(platformViewsController.initializePlatformViewIfNeeded(platformViewId));

    when(platformView.getView()).thenReturn(null);

    // Simulate dispose call from the framework.
    disposePlatformView(jni, platformViewsController, platformViewId);
    verify(platformView, times(1)).dispose();
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterSurfaceView.class,
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class
      })
  public void onEndFrame_destroysOverlaySurfaceAfterFrameOnFlutterSurfaceView() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();

    final int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);

    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    jni.onFirstFrame();

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);

    // Produce a frame that displays a platform view and an overlay surface.
    platformViewsController.onBeginFrame();
    platformViewsController.onDisplayPlatformView(
        platformViewId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        /* viewWidth=*/ 10,
        /* viewHeight=*/ 10,
        /* mutatorsStack=*/ new FlutterMutatorsStack());

    final PlatformOverlayView overlayImageView = mock(PlatformOverlayView.class);
    when(overlayImageView.acquireLatestImage()).thenReturn(true);

    final FlutterOverlaySurface overlaySurface =
        platformViewsController.createOverlaySurface(overlayImageView);
    platformViewsController.onDisplayOverlaySurface(
        overlaySurface.getId(), /* x=*/ 0, /* y=*/ 0, /* width=*/ 10, /* height=*/ 10);

    platformViewsController.onEndFrame();

    // Simulate first frame from the framework.
    jni.onFirstFrame();

    verify(overlayImageView, never()).detachFromRenderer();

    // Produce a frame that doesn't display platform views.
    platformViewsController.onBeginFrame();
    platformViewsController.onEndFrame();

    shadowMainLooper().idle();
    verify(overlayImageView, times(1)).detachFromRenderer();
  }

  @Test
  @Config(shadows = {ShadowFlutterSurfaceView.class, ShadowFlutterJNI.class})
  public void onEndFrame_removesPlatformView() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();

    final int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    final View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);

    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    jni.onFirstFrame();

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);

    // Simulate first frame from the framework.
    jni.onFirstFrame();
    platformViewsController.onBeginFrame();

    platformViewsController.onEndFrame();
    verify(androidView, never()).setVisibility(View.GONE);

    final ViewParent parentView = mock(ViewParent.class);
    when(androidView.getParent()).thenReturn(parentView);
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterSurfaceView.class,
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class
      })
  public void onEndFrame_removesPlatformViewParent() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();

    final int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    final View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);

    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);

    final FlutterView flutterView = attach(jni, platformViewsController);

    jni.onFirstFrame();

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);
    assertTrue(platformViewsController.initializePlatformViewIfNeeded(platformViewId));
    assertEquals(2, flutterView.getChildCount());

    // Simulate first frame from the framework.
    jni.onFirstFrame();
    platformViewsController.onBeginFrame();
    platformViewsController.onEndFrame();

    // Simulate dispose call from the framework.
    disposePlatformView(jni, platformViewsController, platformViewId);
    assertEquals(1, flutterView.getChildCount());
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterSurfaceView.class,
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class
      })
  public void detach_destroysOverlaySurfaces() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();

    final int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);

    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    jni.onFirstFrame();

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);

    // Produce a frame that displays a platform view and an overlay surface.
    platformViewsController.onBeginFrame();
    platformViewsController.onDisplayPlatformView(
        platformViewId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        /* viewWidth=*/ 10,
        /* viewHeight=*/ 10,
        /* mutatorsStack=*/ new FlutterMutatorsStack());

    final PlatformOverlayView overlayImageView = mock(PlatformOverlayView.class);
    when(overlayImageView.acquireLatestImage()).thenReturn(true);

    final FlutterOverlaySurface overlaySurface =
        platformViewsController.createOverlaySurface(overlayImageView);
    // This is OK.
    platformViewsController.onDisplayOverlaySurface(
        overlaySurface.getId(), /* x=*/ 0, /* y=*/ 0, /* width=*/ 10, /* height=*/ 10);

    platformViewsController.detach();

    verify(overlayImageView, times(1)).closeImageReader();
    verify(overlayImageView, times(1)).detachFromRenderer();
  }

  @Test
  @Config(shadows = {ShadowFlutterSurfaceView.class, ShadowFlutterJNI.class})
  public void detachFromView_removesAndDestroysOverlayViews() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();

    final int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);

    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    final FlutterView flutterView = mock(FlutterView.class);
    platformViewsController.attachToView(flutterView);

    final PlatformOverlayView overlayImageView = mock(PlatformOverlayView.class);
    when(overlayImageView.acquireLatestImage()).thenReturn(true);

    final FlutterOverlaySurface overlaySurface =
        platformViewsController.createOverlaySurface(overlayImageView);

    platformViewsController.onDisplayOverlaySurface(
        overlaySurface.getId(), /* x=*/ 0, /* y=*/ 0, /* width=*/ 10, /* height=*/ 10);

    platformViewsController.detachFromView();

    verify(overlayImageView, times(1)).closeImageReader();
    verify(overlayImageView, times(1)).detachFromRenderer();
    verify(flutterView, times(1)).removeView(overlayImageView);
  }

  @Test
  @Config(shadows = {ShadowFlutterSurfaceView.class, ShadowFlutterJNI.class})
  public void destroyOverlaySurfaces_doesNotThrowIfFlutterViewIsDetached() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();

    final int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);

    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    final FlutterView flutterView = mock(FlutterView.class);
    platformViewsController.attachToView(flutterView);

    final PlatformOverlayView overlayImageView = mock(PlatformOverlayView.class);
    when(overlayImageView.acquireLatestImage()).thenReturn(true);

    final FlutterOverlaySurface overlaySurface =
        platformViewsController.createOverlaySurface(overlayImageView);

    platformViewsController.onDisplayOverlaySurface(
        overlaySurface.getId(), /* x=*/ 0, /* y=*/ 0, /* width=*/ 10, /* height=*/ 10);

    platformViewsController.detachFromView();

    platformViewsController.destroyOverlaySurfaces();
    verify(overlayImageView, times(1)).closeImageReader();
    verify(overlayImageView, times(1)).detachFromRenderer();
  }

  @Test
  @Config(shadows = {ShadowFlutterSurfaceView.class, ShadowFlutterJNI.class})
  public void destroyOverlaySurfaces_doesNotRemoveOverlayView() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();

    final int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);

    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    final FlutterView flutterView = mock(FlutterView.class);
    platformViewsController.attachToView(flutterView);

    final PlatformOverlayView overlayImageView = mock(PlatformOverlayView.class);
    when(overlayImageView.acquireLatestImage()).thenReturn(true);

    final FlutterOverlaySurface overlaySurface =
        platformViewsController.createOverlaySurface(overlayImageView);

    platformViewsController.onDisplayOverlaySurface(
        overlaySurface.getId(), /* x=*/ 0, /* y=*/ 0, /* width=*/ 10, /* height=*/ 10);

    platformViewsController.destroyOverlaySurfaces();
    verify(flutterView, never()).removeView(overlayImageView);
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterSurfaceView.class,
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class
      })
  public void onHybridFrame_displaysBackgroundPlatformViewAndOverlay_andReleasesOnExit() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final int platformViewId = 0;
    final int overlaySurfaceId = 1;

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    final FlutterView flutterView = attach(jni, platformViewsController);

    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);
    assertTrue(ShadowFlutterJNI.lastHcViewsAlive);

    final Image bgImage = mock(Image.class);
    final Runnable bgRelease = mock(Runnable.class);
    final Image overlayImage = mock(Image.class);
    final Runnable overlayRelease = mock(Runnable.class);

    platformViewsController.onBeginHybridFrame(bgImage, bgRelease);
    platformViewsController.onDisplayHybridPlatformView(
        platformViewId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        /* viewWidth=*/ 10,
        /* viewHeight=*/ 10,
        /* mutatorsStack=*/ new FlutterMutatorsStack());
    platformViewsController.onDisplayHybridOverlaySurface(
        overlaySurfaceId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        overlayImage,
        overlayRelease);
    platformViewsController.onEndHybridFrame(
        /* isExitFrame=*/ false, /* removeBackgroundAfterTraversal=*/ false);

    final HybridLayerView bgView = flutterView.getHybridCompositionBackgroundView();
    assertNotNull(bgView);
    assertTrue(flutterView.indexOfChild(bgView) != -1);
    assertEquals(1, platformViewsController.getHybridOverlayViews().size());
    final HybridLayerView overlayView =
        platformViewsController.getHybridOverlayViews().get(overlaySurfaceId);
    assertNotNull(overlayView);
    assertTrue(flutterView.indexOfChild(overlayView) != -1);
    assertEquals(
        View.VISIBLE,
        platformViewsController.getPlatformViewParent(platformViewId).getVisibility());

    // Exit frame without background image immediately removes background, overlay, and hides PV.
    platformViewsController.onBeginHybridFrame(null, null);
    platformViewsController.onEndHybridFrame(
        /* isExitFrame=*/ true, /* removeBackgroundAfterTraversal=*/ false);

    assertNull(flutterView.getHybridCompositionBackgroundView());
    assertEquals(-1, flutterView.indexOfChild(bgView));
    assertEquals(0, platformViewsController.getHybridOverlayViews().size());
    assertEquals(-1, flutterView.indexOfChild(overlayView));
    assertEquals(
        View.GONE, platformViewsController.getPlatformViewParent(platformViewId).getVisibility());
    verify(bgRelease, times(1)).run();
    verify(overlayRelease, times(1)).run();
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void onDisplayHybridPlatformView_doesNotApplyOpacity() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final int platformViewId = 0;

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    final View androidView = new View(ApplicationProvider.getApplicationContext());
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);

    // Non-opaque alpha value; opacity is not supported on Hybrid Composition.
    final float translucentOpacity = 0.3f;
    // Arbitrary non-zero layout size for displaying the platform view.
    final int viewSize = 10;
    final FlutterMutatorsStack mutatorsStack = new FlutterMutatorsStack();
    mutatorsStack.pushOpacity(translucentOpacity);

    platformViewsController.onBeginHybridFrame(null, null);
    platformViewsController.onDisplayHybridPlatformView(
        platformViewId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ viewSize,
        /* height=*/ viewSize,
        /* viewWidth=*/ viewSize,
        /* viewHeight=*/ viewSize,
        mutatorsStack);

    final FlutterMutatorView parentView =
        platformViewsController.getPlatformViewParent(platformViewId);
    assertNotNull(parentView);
    assertEquals(View.VISIBLE, parentView.getVisibility());
    // Exact float match against default opaque alpha (1.0f).
    assertEquals(1.0f, parentView.getAlpha(), 0.0f);
    assertEquals(View.LAYER_TYPE_NONE, parentView.getLayerType());
    final LayoutParams childParams = (LayoutParams) androidView.getLayoutParams();
    assertEquals(Gravity.LEFT | Gravity.TOP, childParams.gravity);

    disposePlatformView(jni, platformViewsController, platformViewId);
  }

  @Test
  @Config(
      sdk = Build.VERSION_CODES.P,
      shadows = {
        ShadowFlutterSurfaceView.class,
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class
      })
  public void onDisplayHybridOverlaySurface_drawsFullScreenImageAtNegativeOrigin() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    final Image overlayImage = mock(Image.class);
    final Image.Plane plane = mock(Image.Plane.class);
    // 4x4 RGBA_8888 buffer: 4 bytes per pixel, 16-byte row stride, 64 bytes total.
    when(plane.getRowStride()).thenReturn(16);
    when(plane.getPixelStride()).thenReturn(4);
    when(plane.getBuffer()).thenReturn(ByteBuffer.allocate(64));
    when(overlayImage.getHeight()).thenReturn(4);
    when(overlayImage.getPlanes()).thenReturn(new Image.Plane[] {plane});
    final Runnable overlayRelease = mock(Runnable.class);

    platformViewsController.onBeginHybridFrame(null, null);
    platformViewsController.onDisplayHybridOverlaySurface(
        /* id=*/ 7,
        /* x=*/ 10,
        /* y=*/ 25,
        /* width=*/ 30,
        /* height=*/ 40,
        overlayImage,
        overlayRelease);

    final HybridLayerView overlayView = platformViewsController.getHybridOverlayViews().get(7);
    assertNotNull(overlayView);
    final FrameLayout.LayoutParams lp = (FrameLayout.LayoutParams) overlayView.getLayoutParams();
    assertEquals(10, lp.leftMargin);
    assertEquals(25, lp.topMargin);
    assertEquals(30, lp.width);
    assertEquals(40, lp.height);

    final Canvas canvas = mock(Canvas.class);
    overlayView.onDraw(canvas);
    verify(canvas, times(1)).drawBitmap(any(Bitmap.class), eq(-10f), eq(-25f), isNull());
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterSurfaceView.class,
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class
      })
  public void onHybridFrame_disposeRemovesPlatformViewParentAndClearsHcAlive() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final int platformViewId = 0;

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    final FlutterView flutterView = attach(jni, platformViewsController);

    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);
    assertTrue(platformViewsController.initializePlatformViewIfNeeded(platformViewId));
    assertEquals(2, flutterView.getChildCount());
    assertTrue(ShadowFlutterJNI.lastHcViewsAlive);

    disposePlatformView(jni, platformViewsController, platformViewId);
    assertEquals(1, flutterView.getChildCount());
    assertFalse(ShadowFlutterJNI.lastHcViewsAlive);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void onHybridFrame_whenSynchronizeDisabled_syncsFlagAndSkipsBackgroundLayer() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final int platformViewId = 0;

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    final FlutterView flutterView = attach(jni, platformViewsController);

    synchronizeToNativeViewHierarchy(jni, platformViewsController, false);
    assertFalse(ShadowFlutterJNI.lastSynchronizeToNativeViewHierarchy);

    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);
    platformViewsController.onBeginHybridFrame(null, null);
    platformViewsController.onDisplayHybridPlatformView(
        platformViewId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        /* viewWidth=*/ 10,
        /* viewHeight=*/ 10,
        /* mutatorsStack=*/ new FlutterMutatorsStack());
    platformViewsController.onEndHybridFrame(
        /* isExitFrame=*/ false, /* removeBackgroundAfterTraversal=*/ true);

    assertNull(flutterView.getHybridCompositionBackgroundView());
    assertEquals(2, flutterView.getChildCount());
    assertTrue(flutterView.getChildAt(1) instanceof FlutterMutatorView);
    disposePlatformView(jni, platformViewsController, platformViewId);
  }

  @Test
  @Config(shadows = {ShadowFlutterSurfaceView.class, ShadowFlutterJNI.class})
  public void detachFromViewAndTeardown_releaseHybridViewsAndImages() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    final FlutterView flutterView = attach(jni, platformViewsController);

    final Image bgImage = mock(Image.class);
    final Runnable bgRelease = mock(Runnable.class);
    final Image overlayImage = mock(Image.class);
    final Runnable overlayRelease = mock(Runnable.class);

    platformViewsController.onBeginHybridFrame(bgImage, bgRelease);
    platformViewsController.onDisplayHybridOverlaySurface(
        /* id=*/ 2,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        overlayImage,
        overlayRelease);
    platformViewsController.onEndHybridFrame(
        /* isExitFrame=*/ false, /* removeBackgroundAfterTraversal=*/ false);

    // Deferred teardown hides immediately and removes on the next looper tick.
    platformViewsController.teardownHybridCompositionViews(false);
    verify(bgRelease, times(1)).run();
    verify(overlayRelease, times(1)).run();
    assertEquals(View.GONE, platformViewsController.getHybridOverlayViews().get(2).getVisibility());

    shadowMainLooper().idle();
    assertEquals(0, platformViewsController.getHybridOverlayViews().size());
    assertNull(flutterView.getHybridCompositionBackgroundView());

    // After detachFromView(), incoming images are released immediately without leaking.
    platformViewsController.detachFromView();
    final Runnable detachedBgRelease = mock(Runnable.class);
    final Runnable detachedOverlayRelease = mock(Runnable.class);
    platformViewsController.onBeginHybridFrame(mock(Image.class), detachedBgRelease);
    platformViewsController.onDisplayHybridOverlaySurface(
        /* id=*/ 3,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        mock(Image.class),
        detachedOverlayRelease);
    verify(detachedBgRelease, times(1)).run();
    verify(detachedOverlayRelease, times(1)).run();
  }

  @Test
  @Config(
      shadows = {
        ShadowSurfaceViewWithLifecycle.class,
        ShadowFlutterJNIWithSurfaceLifecycle.class,
        ShadowPlatformTaskQueue.class
      })
  public void surfaceDestroyed_keepsHybridCompositionFrameUntilNextPacket() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final int platformViewId = 0;
    final int overlaySurfaceId = 1;

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    // FlutterEngine does this; it is how surface events on FlutterJNI reach the controller.
    jni.setPlatformViewsController(platformViewsController);
    platformViewsController.setFlutterJNI(jni);
    final FlutterView flutterView = attach(jni, platformViewsController);
    final FlutterSurfaceView rootSurface = (FlutterSurfaceView) flutterView.getChildAt(0);
    final ShadowSurfaceViewWithLifecycle.LifecycleSurfaceHolder holder =
        (ShadowSurfaceViewWithLifecycle.LifecycleSurfaceHolder) rootSurface.getHolder();

    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);

    final Runnable bgRelease = mock(Runnable.class);
    final Runnable overlayRelease = mock(Runnable.class);
    platformViewsController.onBeginHybridFrame(mock(Image.class), bgRelease);
    platformViewsController.onDisplayHybridPlatformView(
        platformViewId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        /* viewWidth=*/ 10,
        /* viewHeight=*/ 10,
        /* mutatorsStack=*/ new FlutterMutatorsStack());
    platformViewsController.onDisplayHybridOverlaySurface(
        overlaySurfaceId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        mock(Image.class),
        overlayRelease);
    platformViewsController.onEndHybridFrame(
        /* isExitFrame=*/ false, /* removeBackgroundAfterTraversal=*/ false);

    final HybridLayerView bgView = flutterView.getHybridCompositionBackgroundView();
    final HybridLayerView overlayView =
        platformViewsController.getHybridOverlayViews().get(overlaySurfaceId);
    final View platformViewParent = platformViewsController.getPlatformViewParent(platformViewId);
    assertNotNull(bgView);
    assertNotNull(overlayView);
    assertEquals(0.0f, rootSurface.getAlpha(), 0.0f);

    // The app goes to the background: Android destroys the SurfaceView's surface.
    holder.destroySurface();
    shadowMainLooper().idle();

    // The window's first draw after the surface comes back happens before the engine's first
    // frame reaches the UI thread, so everything that frame needs must still be in place.
    assertSame(bgView, flutterView.getHybridCompositionBackgroundView());
    assertTrue(flutterView.indexOfChild(bgView) != -1);
    assertEquals(View.VISIBLE, bgView.getVisibility());
    assertTrue(flutterView.indexOfChild(overlayView) != -1);
    assertEquals(View.VISIBLE, overlayView.getVisibility());
    assertEquals(View.VISIBLE, platformViewParent.getVisibility());
    assertEquals(0.0f, rootSurface.getAlpha(), 0.0f);
    verify(bgRelease, never()).run();
    verify(overlayRelease, never()).run();

    // The app returns: a new surface, then the next packet replaces the retained frame.
    holder.createSurface();
    final Runnable nextBgRelease = mock(Runnable.class);
    final Runnable nextOverlayRelease = mock(Runnable.class);
    platformViewsController.onBeginHybridFrame(mock(Image.class), nextBgRelease);
    platformViewsController.onDisplayHybridPlatformView(
        platformViewId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        /* viewWidth=*/ 10,
        /* viewHeight=*/ 10,
        /* mutatorsStack=*/ new FlutterMutatorsStack());
    platformViewsController.onDisplayHybridOverlaySurface(
        overlaySurfaceId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        mock(Image.class),
        nextOverlayRelease);
    platformViewsController.onEndHybridFrame(
        /* isExitFrame=*/ false, /* removeBackgroundAfterTraversal=*/ false);

    assertSame(bgView, flutterView.getHybridCompositionBackgroundView());
    assertSame(overlayView, platformViewsController.getHybridOverlayViews().get(overlaySurfaceId));
    assertEquals(View.VISIBLE, platformViewParent.getVisibility());
    assertEquals(0.0f, rootSurface.getAlpha(), 0.0f);
    verify(bgRelease, times(1)).run();
    verify(overlayRelease, times(1)).run();
    verify(nextBgRelease, never()).run();
    verify(nextOverlayRelease, never()).run();
  }

  @Test
  @Config(
      shadows = {
        ShadowSurfaceViewWithLifecycle.class,
        ShadowFlutterJNIWithSurfaceLifecycle.class,
        ShadowPlatformTaskQueue.class
      })
  public void surfaceRecreated_exitPacketRemovesRetainedHybridCompositionFrame() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final int platformViewId = 0;
    final int overlaySurfaceId = 1;

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    jni.setPlatformViewsController(platformViewsController);
    platformViewsController.setFlutterJNI(jni);
    final FlutterView flutterView = attach(jni, platformViewsController);
    final FlutterSurfaceView rootSurface = (FlutterSurfaceView) flutterView.getChildAt(0);
    final ShadowSurfaceViewWithLifecycle.LifecycleSurfaceHolder holder =
        (ShadowSurfaceViewWithLifecycle.LifecycleSurfaceHolder) rootSurface.getHolder();

    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);

    final Runnable bgRelease = mock(Runnable.class);
    final Runnable overlayRelease = mock(Runnable.class);
    platformViewsController.onBeginHybridFrame(mock(Image.class), bgRelease);
    platformViewsController.onDisplayHybridPlatformView(
        platformViewId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        /* viewWidth=*/ 10,
        /* viewHeight=*/ 10,
        /* mutatorsStack=*/ new FlutterMutatorsStack());
    platformViewsController.onDisplayHybridOverlaySurface(
        overlaySurfaceId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        mock(Image.class),
        overlayRelease);
    platformViewsController.onEndHybridFrame(
        /* isExitFrame=*/ false, /* removeBackgroundAfterTraversal=*/ false);
    final HybridLayerView bgView = flutterView.getHybridCompositionBackgroundView();
    assertNotNull(bgView);

    holder.destroySurface();
    shadowMainLooper().idle();
    holder.createSurface();

    // The first frame on the new surface has no platform view: the engine ends the session.
    platformViewsController.onBeginHybridFrame(null, null);
    platformViewsController.onEndHybridFrame(
        /* isExitFrame=*/ true, /* removeBackgroundAfterTraversal=*/ false);

    assertNull(flutterView.getHybridCompositionBackgroundView());
    assertEquals(-1, flutterView.indexOfChild(bgView));
    assertEquals(0, platformViewsController.getHybridOverlayViews().size());
    assertEquals(
        View.GONE, platformViewsController.getPlatformViewParent(platformViewId).getVisibility());
    assertEquals(1.0f, rootSurface.getAlpha(), 0.0f);
    verify(bgRelease, times(1)).run();
    verify(overlayRelease, times(1)).run();
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void detach_keepsPlatformViewVisibleWhenFramePacketsAreNotUsed() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final int platformViewId = 0;

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);
    jni.onFirstFrame();

    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);

    // The engine merges the raster thread for Hybrid Composition: it displays the platform view
    // without a Frame Packet.
    platformViewsController.onBeginFrame();
    platformViewsController.onDisplayPlatformView(
        platformViewId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        /* viewWidth=*/ 10,
        /* viewHeight=*/ 10,
        /* mutatorsStack=*/ new FlutterMutatorsStack());
    final View platformViewParent = platformViewsController.getPlatformViewParent(platformViewId);
    assertEquals(View.VISIBLE, platformViewParent.getVisibility());

    // Tearing down the Frame Packet presentation must leave the views of that engine alone.
    platformViewsController.detachFromView();
    assertEquals(View.VISIBLE, platformViewParent.getVisibility());
    platformViewsController.detach();
    assertEquals(View.VISIBLE, platformViewParent.getVisibility());
  }

  @Test
  public void checkInputConnectionProxy_falseIfViewIsNull() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    boolean shouldProxying = platformViewsController.checkInputConnectionProxy(null);
    assertFalse(shouldProxying);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void convertPlatformViewRenderSurfaceAsDefault() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();

    final int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    final View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);

    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    final FlutterView flutterView = attach(jni, platformViewsController);

    jni.onFirstFrame();

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);

    // Produce a frame that displays a platform view and an overlay surface.
    platformViewsController.onBeginFrame();
    platformViewsController.onDisplayPlatformView(
        platformViewId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        /* viewWidth=*/ 10,
        /* viewHeight=*/ 10,
        /* mutatorsStack=*/ new FlutterMutatorsStack());

    assertEquals(3, flutterView.getChildCount());

    final View view = flutterView.getChildAt(1);
    assertTrue(view instanceof FlutterImageView);

    // Simulate dispose call from the framework.
    disposePlatformView(jni, platformViewsController, platformViewId);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void dontConverRenderSurfaceWhenFlagIsTrue() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();

    final int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    final View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);

    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    final FlutterView flutterView = attach(jni, platformViewsController);

    jni.onFirstFrame();

    // Simulate setting render surface conversion flag.
    synchronizeToNativeViewHierarchy(jni, platformViewsController, false);

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);

    // Produce a frame that displays a platform view and an overlay surface.
    platformViewsController.onBeginFrame();
    platformViewsController.onDisplayPlatformView(
        platformViewId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ 10,
        /* height=*/ 10,
        /* viewWidth=*/ 10,
        /* viewHeight=*/ 10,
        /* mutatorsStack=*/ new FlutterMutatorsStack());

    assertEquals(2, flutterView.getChildCount());
    assertFalse(flutterView.getChildAt(0) instanceof PlatformOverlayView);
    assertTrue(flutterView.getChildAt(1) instanceof FlutterMutatorView);

    // Simulate dispose call from the framework.
    disposePlatformView(jni, platformViewsController, platformViewId);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void onDisplayPlatformView_doesNotApplyOpacity() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final int platformViewId = 0;

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    final View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);

    // Non-opaque alpha value; Classic Hybrid Composition must leave parent alpha at 1.0f so
    // SurfaceView hole-punching is not promoted into an offscreen layer.
    final float translucentOpacity = 0.3f;
    // Arbitrary non-zero layout size for displaying the platform view.
    final int viewSize = 10;
    final FlutterMutatorsStack mutatorsStack = new FlutterMutatorsStack();
    mutatorsStack.pushOpacity(translucentOpacity);

    platformViewsController.onBeginFrame();
    platformViewsController.onDisplayPlatformView(
        platformViewId,
        /* x=*/ 0,
        /* y=*/ 0,
        /* width=*/ viewSize,
        /* height=*/ viewSize,
        /* viewWidth=*/ viewSize,
        /* viewHeight=*/ viewSize,
        mutatorsStack);

    final FlutterMutatorView parentView =
        platformViewsController.getPlatformViewParent(platformViewId);
    assertNotNull(parentView);
    assertEquals(View.VISIBLE, parentView.getVisibility());
    // Exact float match against default opaque alpha (1.0f).
    assertEquals(1.0f, parentView.getAlpha(), 0.0f);
    assertEquals(View.LAYER_TYPE_NONE, parentView.getLayerType());

    disposePlatformView(jni, platformViewsController, platformViewId);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void reattachToFlutterView() {
    PlatformViewsController platformViewsController = new PlatformViewsController();
    platformViewsController.setSoftwareRendering(true);

    int platformViewId = 100;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    FlutterView initFlutterView = mock(FlutterView.class);
    attachToFlutterView(jni, platformViewsController, initFlutterView);

    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);
    verify(initFlutterView, times(1)).addView(any(PlatformViewWrapper.class));

    platformViewsController.detachFromView();
    verify(initFlutterView, times(1)).removeView(any(PlatformViewWrapper.class));

    FlutterView newFlutterView = mock(FlutterView.class);
    platformViewsController.attachToView(newFlutterView);
    verify(newFlutterView, times(1)).addView(any(PlatformViewWrapper.class));
  }

  @Config(
      shadows = {
        ShadowFlutterSurfaceView.class,
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class
      })
  public void revertImageViewAndRemoveImageView() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();

    final int platformViewId = 0;
    assertNull(platformViewsController.getPlatformViewById(platformViewId));

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    final View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);

    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);

    final FlutterView flutterView = attach(jni, platformViewsController);

    jni.onFirstFrame();

    // Simulate create call from the framework.
    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);

    // The simulation creates an Overlay on top of the PlatformView
    // This is going to be called `flutterView.convertToImageView`
    platformViewsController.createOverlaySurface();
    platformViewsController.onDisplayOverlaySurface(platformViewId, 0, 0, 10, 10);

    // This will contain three views: Background ImageView、PlatformView、Overlay ImageView
    assertEquals(3, flutterView.getChildCount());

    FlutterImageView imageView = flutterView.getCurrentImageSurface();

    // Make sure the ImageView is inside the current FlutterView.
    assertNotNull(imageView);
    assertTrue(flutterView.indexOfChild(imageView) != -1);

    // Make sure the overlayView is inside the current FlutterView
    assertTrue(platformViewsController.getOverlayLayerViews().size() != 0);
    PlatformOverlayView overlayView = platformViewsController.getOverlayLayerViews().get(0);
    assertNotNull(overlayView);
    assertTrue(flutterView.indexOfChild(overlayView) != -1);

    // Simulate in a new frame, there's no PlatformView, which is called
    // `flutterView.revertImageView`. And register a `FlutterUiDisplayListener` callback.
    // During callback execution it will invoke `flutterImageView.detachFromRenderer()`.
    platformViewsController.onBeginFrame();
    platformViewsController.onEndFrame();

    // Invoke all registered `FlutterUiDisplayListener` callback
    jni.onFirstFrame();

    assertNull(flutterView.getCurrentImageSurface());

    // Make sure the background ImageVIew is not in the FlutterView
    assertEquals(-1, flutterView.indexOfChild(imageView));

    // Make sure the overlay ImageVIew is not in the FlutterView
    assertEquals(-1, flutterView.indexOfChild(overlayView));
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void onRejectGesture_informsMutatorViewFlutterWonGesture_forHybridComposition() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final int platformViewId = 0;

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    final View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    createPlatformView(jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ true);
    assertTrue(platformViewsController.initializePlatformViewIfNeeded(platformViewId));

    final FlutterMutatorView parent = platformViewsController.getPlatformViewParent(platformViewId);
    assertNotNull(parent);
    assertFalse(parent.getFlutterWonGesture());

    // Without active gesture, rejectGesture has no effect.
    final Map<String, Object> idleArgs = new HashMap<>();
    idleArgs.put("id", platformViewId);
    idleArgs.put("gestureId", 100L);
    jni.handlePlatformMessage(
        "flutter/platform_views",
        encodeMethodCall(new MethodCall("rejectGesture", idleArgs)),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
    assertFalse(parent.getFlutterWonGesture());

    // Start active gesture with downTime 100.
    final MotionEvent downEvent =
        MotionEvent.obtain(100, 100, MotionEvent.ACTION_DOWN, 0.0f, 0.0f, 0);
    final MotionEventTracker.MotionEventId eventId =
        MotionEventTracker.getInstance().track(downEvent);
    parent.onTouchEvent(downEvent);

    // Mismatched gestureId does not set flutterWonGesture.
    final Map<String, Object> mismatchArgs = new HashMap<>();
    mismatchArgs.put("id", platformViewId);
    mismatchArgs.put("gestureId", 99999L);
    jni.handlePlatformMessage(
        "flutter/platform_views",
        encodeMethodCall(new MethodCall("rejectGesture", mismatchArgs)),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
    assertFalse(parent.getFlutterWonGesture());

    // Send rejectGesture via channel with matching gestureId.
    final Map<String, Object> args = new HashMap<>();
    args.put("id", platformViewId);
    args.put("gestureId", eventId.getId());
    final MethodCall rejectCall = new MethodCall("rejectGesture", args);
    jni.handlePlatformMessage(
        "flutter/platform_views", encodeMethodCall(rejectCall), /*replyId=*/ 0, /*messageData=*/ 0);

    assertTrue(parent.getFlutterWonGesture());

    // Subsequent ACTION_MOVE triggers unbuffered dispatch and consumes flutterWonGesture.
    final MotionEvent moveEvent =
        MotionEvent.obtain(100, 101, MotionEvent.ACTION_MOVE, 0.0f, 0.0f, 0);
    parent.onTouchEvent(moveEvent);
    assertFalse(parent.getFlutterWonGesture());
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void onRejectGesture_informsViewWrapperFlutterWonGesture_forTextureLayer() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final int platformViewId = 0;

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    final View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);

    final PlatformViewWrapper wrapper = platformViewsController.getViewWrapper(platformViewId);
    assertNotNull(wrapper);
    assertFalse(wrapper.getFlutterWonGesture());

    // Without active gesture, rejectGesture has no effect.
    final Map<String, Object> idleArgs = new HashMap<>();
    idleArgs.put("id", platformViewId);
    idleArgs.put("gestureId", 100L);
    jni.handlePlatformMessage(
        "flutter/platform_views",
        encodeMethodCall(new MethodCall("rejectGesture", idleArgs)),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
    assertFalse(wrapper.getFlutterWonGesture());

    // Start active gesture with downTime 100.
    final MotionEvent downEvent =
        MotionEvent.obtain(100, 100, MotionEvent.ACTION_DOWN, 0.0f, 0.0f, 0);
    final MotionEventTracker.MotionEventId eventId =
        MotionEventTracker.getInstance().track(downEvent);
    wrapper.onTouchEvent(downEvent);

    // Mismatched gestureId does not set flutterWonGesture.
    final Map<String, Object> mismatchArgs = new HashMap<>();
    mismatchArgs.put("id", platformViewId);
    mismatchArgs.put("gestureId", 99999L);
    jni.handlePlatformMessage(
        "flutter/platform_views",
        encodeMethodCall(new MethodCall("rejectGesture", mismatchArgs)),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
    assertFalse(wrapper.getFlutterWonGesture());

    // Send rejectGesture via channel with matching gestureId.
    final Map<String, Object> args = new HashMap<>();
    args.put("id", platformViewId);
    args.put("gestureId", eventId.getId());
    final MethodCall rejectCall = new MethodCall("rejectGesture", args);
    jni.handlePlatformMessage(
        "flutter/platform_views", encodeMethodCall(rejectCall), /*replyId=*/ 0, /*messageData=*/ 0);

    assertTrue(wrapper.getFlutterWonGesture());

    // Subsequent ACTION_MOVE triggers unbuffered dispatch and consumes flutterWonGesture.
    final MotionEvent moveEvent =
        MotionEvent.obtain(100, 101, MotionEvent.ACTION_MOVE, 0.0f, 0.0f, 0);
    wrapper.onTouchEvent(moveEvent);
    assertFalse(wrapper.getFlutterWonGesture());
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void offset_updatesViewWrapperOffsetWithoutRequestingLayout() {
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final int platformViewId = 0;

    final PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    final PlatformView platformView = mock(PlatformView.class);
    final View androidView = new View(ApplicationProvider.getApplicationContext());
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    final FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    createPlatformView(
        jni, platformViewsController, platformViewId, "testType", /* hybrid=*/ false);

    final PlatformViewWrapper wrapper = platformViewsController.getViewWrapper(platformViewId);
    assertNotNull(wrapper);
    final View parent = (View) wrapper.getParent();
    parent.measure(
        View.MeasureSpec.makeMeasureSpec(100, View.MeasureSpec.EXACTLY),
        View.MeasureSpec.makeMeasureSpec(100, View.MeasureSpec.EXACTLY));
    parent.layout(0, 0, 100, 100);
    assertFalse(wrapper.isLayoutRequested());

    final Map<String, Object> offsetArgs = new HashMap<>();
    offsetArgs.put("id", platformViewId);
    offsetArgs.put("top", 20.0);
    offsetArgs.put("left", 10.0);
    jni.handlePlatformMessage(
        "flutter/platform_views",
        encodeMethodCall(new MethodCall("offset", offsetArgs)),
        /*replyId=*/ 0,
        /*messageData=*/ 0);

    assertFalse(wrapper.isLayoutRequested());
    assertEquals(10, wrapper.getLeft());
    assertEquals(20, wrapper.getTop());
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void configureForTextureLayerComposition_resizesRenderTargetBeforeGettingSurface() {
    FlutterRenderer.debugDisableSurfaceClear = false;
    final PlatformViewsController platformViewsController = new PlatformViewsController();
    final FlutterJNI jni = new FlutterJNI();
    platformViewsController.setFlutterJNI(jni);
    attach(jni, platformViewsController);

    final Surface surface = mock(Surface.class);
    final android.graphics.Canvas canvas = mock(android.graphics.Canvas.class);
    when(surface.lockHardwareCanvas()).thenReturn(canvas);
    final TextureRegistry.SurfaceProducer surfaceProducer =
        mock(TextureRegistry.SurfaceProducer.class);
    when(surfaceProducer.getSurface()).thenReturn(surface);
    when(platformViewsController.textureRegistry.createSurfaceProducer(any()))
        .thenReturn(surfaceProducer);

    final PlatformViewRegistry registry = platformViewsController.getRegistry();
    registry.registerViewFactory(
        CountingPlatformView.VIEW_TYPE_ID,
        new PlatformViewFactory(StandardMessageCodec.INSTANCE) {
          @Override
          public PlatformView create(Context context, int viewId, Object args) {
            return new CountingPlatformView(context);
          }
        });

    final int viewId = 0;
    final PlatformViewCreationRequest request =
        new PlatformViewCreationRequest(
            viewId,
            CountingPlatformView.VIEW_TYPE_ID,
            0,
            0,
            128,
            256,
            View.LAYOUT_DIRECTION_LTR,
            null);
    final PlatformView pView = platformViewsController.createPlatformView(request, true);
    platformViewsController.configureForTextureLayerComposition(pView, request);

    final InOrder inOrder = inOrder(surfaceProducer, surface);
    inOrder.verify(surfaceProducer).setSize(128, 256);
    inOrder.verify(surfaceProducer).getSurface();
    inOrder.verify(surface).lockHardwareCanvas();
    inOrder.verify(surface).unlockCanvasAndPost(canvas);
    verify(surfaceProducer, times(1)).setSize(128, 256);
  }

  private static ByteBuffer encodeMethodCall(MethodCall call) {
    final ByteBuffer buffer = StandardMethodCodec.INSTANCE.encodeMethodCall(call);
    buffer.rewind();
    return buffer;
  }

  /** Decodes the reply to the most recent platform message, which all use a reply id of 0. */
  @SuppressWarnings("unchecked")
  private static Map<String, Object> lastResponse() {
    final ByteBuffer response = ShadowFlutterJNI.getResponses().get(0);
    response.position(0);
    return (Map<String, Object>) StandardMethodCodec.INSTANCE.decodeEnvelope(response);
  }

  private static void createPlatformView(
      FlutterJNI jni,
      PlatformViewsController platformViewsController,
      int platformViewId,
      String viewType,
      boolean hybrid) {
    final Map<String, Object> args = new HashMap<>();
    args.put("hybrid", hybrid);
    args.put("id", platformViewId);
    args.put("viewType", viewType);
    args.put("direction", 0);
    args.put("width", 1.0);
    args.put("height", 1.0);

    final MethodCall platformCreateMethodCall = new MethodCall("create", args);

    jni.handlePlatformMessage(
        "flutter/platform_views",
        encodeMethodCall(platformCreateMethodCall),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
  }

  private static void setLayoutDirection(
      FlutterJNI jni,
      PlatformViewsController platformViewsController,
      int platformViewId,
      int direction) {
    final Map<String, Object> args = new HashMap<>();
    args.put("id", platformViewId);
    args.put("direction", direction);

    final MethodCall platformSetDirectionMethodCall = new MethodCall("setDirection", args);

    jni.handlePlatformMessage(
        "flutter/platform_views",
        encodeMethodCall(platformSetDirectionMethodCall),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
  }

  private static void resize(
      FlutterJNI jni,
      PlatformViewsController platformViewsController,
      int platformViewId,
      double width,
      double height) {
    final Map<String, Object> args = new HashMap<>();
    args.put("id", platformViewId);
    args.put("width", width);
    args.put("height", height);

    final MethodCall platformResizeMethodCall = new MethodCall("resize", args);

    jni.handlePlatformMessage(
        "flutter/platform_views",
        encodeMethodCall(platformResizeMethodCall),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
  }

  private static void disposePlatformView(
      FlutterJNI jni, PlatformViewsController platformViewsController, int platformViewId) {

    final Map<String, Object> args = new HashMap<>();
    args.put("hybrid", true);
    args.put("id", platformViewId);

    final MethodCall platformDisposeMethodCall = new MethodCall("dispose", args);

    jni.handlePlatformMessage(
        "flutter/platform_views",
        encodeMethodCall(platformDisposeMethodCall),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
  }

  private static void synchronizeToNativeViewHierarchy(
      FlutterJNI jni, PlatformViewsController platformViewsController, boolean yes) {

    final MethodCall convertMethodCall = new MethodCall("synchronizeToNativeViewHierarchy", yes);

    jni.handlePlatformMessage(
        "flutter/platform_views",
        encodeMethodCall(convertMethodCall),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
  }

  private static FlutterView attach(
      FlutterJNI jni, PlatformViewsController platformViewsController) {
    final Context context = ApplicationProvider.getApplicationContext();
    final FlutterView flutterView =
        new FlutterView(context, new FlutterSurfaceView(context)) {
          @Override
          public FlutterImageView createImageView() {
            final FlutterImageView view = mock(FlutterImageView.class);
            when(view.acquireLatestImage()).thenReturn(true);
            return mock(FlutterImageView.class);
          }
        };
    attachToFlutterView(jni, platformViewsController, flutterView);
    return flutterView;
  }

  private static void attachToFlutterView(
      FlutterJNI jni, PlatformViewsController platformViewsController, FlutterView flutterView) {
    final DartExecutor executor = new DartExecutor(jni, mock(AssetManager.class));
    executor.onAttachedToJNI();

    final Context context = ApplicationProvider.getApplicationContext();
    final TextureRegistry registry =
        spy(
            new TextureRegistry() {
              public void TextureRegistry() {}

              @NonNull
              @Override
              public SurfaceTextureEntry createSurfaceTexture() {
                return registerSurfaceTexture(mock(SurfaceTexture.class));
              }

              @NonNull
              @Override
              public SurfaceTextureEntry registerSurfaceTexture(
                  @NonNull SurfaceTexture surfaceTexture) {
                return new SurfaceTextureEntry() {
                  @NonNull
                  @Override
                  public SurfaceTexture surfaceTexture() {
                    return mock(SurfaceTexture.class);
                  }

                  @Override
                  public long id() {
                    return 0;
                  }

                  @Override
                  public void release() {}
                };
              }

              @NonNull
              @Override
              public ImageTextureEntry createImageTexture() {
                return new ImageTextureEntry() {
                  @Override
                  public long id() {
                    return 0;
                  }

                  @Override
                  public void release() {}

                  @Override
                  public void pushImage(Image image) {}
                };
              }

              @NonNull
              @Override
              public SurfaceProducer createSurfaceProducer(SurfaceLifecycle lifecycle) {
                return new SurfaceProducer() {
                  private int width = 0;
                  private int height = 0;

                  @Override
                  public void setCallback(SurfaceProducer.Callback cb) {}

                  @Override
                  public long id() {
                    return 0;
                  }

                  @Override
                  public void release() {}

                  @Override
                  public int getWidth() {
                    return width;
                  }

                  @Override
                  public int getHeight() {
                    return height;
                  }

                  @Override
                  public void setSize(int width, int height) {
                    this.width = width;
                    this.height = height;
                  }

                  @Override
                  public Surface getSurface() {
                    return null;
                  }

                  @Override
                  public Surface getForcedNewSurface() {
                    return null;
                  }

                  @Override
                  public boolean handlesCropAndRotation() {
                    return false;
                  }

                  public void scheduleFrame() {}
                };
              }
            });

    PlatformViewsController2 secondController = new PlatformViewsController2();
    secondController.setRegistry(new PlatformViewRegistryImpl());

    PlatformViewsControllerDelegator platformViewsControllerDelegator =
        new PlatformViewsControllerDelegator(platformViewsController, secondController);

    final FlutterEngine engine = mock(FlutterEngine.class);
    when(engine.getRenderer()).thenReturn(new FlutterRenderer(jni));
    when(engine.getMouseCursorChannel()).thenReturn(mock(MouseCursorChannel.class));
    when(engine.getTextInputChannel()).thenReturn(mock(TextInputChannel.class));
    when(engine.getSettingsChannel()).thenReturn(new SettingsChannel(executor));
    when(engine.getScribeChannel()).thenReturn(mock(ScribeChannel.class));
    when(engine.getPlatformViewsController()).thenReturn(platformViewsController);
    when(engine.getPlatformViewsController2()).thenReturn(secondController);
    when(engine.getPlatformViewsControllerDelegator()).thenReturn(platformViewsControllerDelegator);
    when(engine.getLocalizationPlugin()).thenReturn(mock(LocalizationPlugin.class));
    when(engine.getAccessibilityChannel()).thenReturn(mock(AccessibilityChannel.class));
    when(engine.getDartExecutor()).thenReturn(executor);

    flutterView.attachToFlutterEngine(engine);
    platformViewsController.attachToView(flutterView);
    platformViewsControllerDelegator.attach(context, registry, executor);
  }

  /**
   * For convenience when writing tests, this allows us to make fake messages from Flutter via
   * Platform Channels. Typically those calls happen on the ui thread which dispatches to the
   * platform thread. Since tests run on the platform thread it makes it difficult to test without
   * this, but isn't technically required.
   */
  @Implements(io.flutter.embedding.engine.dart.PlatformTaskQueue.class)
  public static class ShadowPlatformTaskQueue {
    @Implementation
    public void dispatch(Runnable runnable) {
      runnable.run();
    }
  }

  /**
   * The shadow class of {@link Presentation} to simulate Presentation showing logic.
   *
   * <p>Robolectric doesn't support VirtualDisplay creating correctly now, so this shadow class is
   * used to simulate custom logic for Presentation.
   */
  @Implements(Presentation.class)
  public static class ShadowPresentation extends ShadowDialog {
    private boolean isShowing = false;

    public ShadowPresentation() {}

    @Implementation
    protected void show() {
      isShowing = true;
    }

    @Implementation
    protected void dismiss() {
      isShowing = false;
    }

    @Implementation
    protected boolean isShowing() {
      return isShowing;
    }
  }

  @Implements(FlutterJNI.class)
  public static class ShadowFlutterJNI {
    private static SparseArray<ByteBuffer> replies = new SparseArray<>();
    static boolean lastHcViewsAlive = false;
    static boolean lastSynchronizeToNativeViewHierarchy = true;
    static boolean lastRootSurfaceTransparent = false;

    public ShadowFlutterJNI() {}

    @Implementation
    public void updateHybridCompositionState(
        boolean hcViewsAlive,
        boolean synchronizeToNativeViewHierarchy,
        boolean rootSurfaceTransparent) {
      lastHcViewsAlive = hcViewsAlive;
      lastSynchronizeToNativeViewHierarchy = synchronizeToNativeViewHierarchy;
      lastRootSurfaceTransparent = rootSurfaceTransparent;
    }

    @Implementation
    public boolean getIsSoftwareRenderingEnabled() {
      return false;
    }

    @Implementation
    public long performNativeAttach(FlutterJNI flutterJNI) {
      return 1;
    }

    @Implementation
    public void dispatchPlatformMessage(
        String channel, ByteBuffer message, int position, int responseId) {}

    @Implementation
    public void onSurfaceCreated(Surface surface) {}

    @Implementation
    public void onSurfaceDestroyed() {}

    @Implementation
    public void onSurfaceWindowChanged(Surface surface) {}

    @Implementation
    public void setViewportMetrics(
        float devicePixelRatio,
        int physicalWidth,
        int physicalHeight,
        int physicalPaddingTop,
        int physicalPaddingRight,
        int physicalPaddingBottom,
        int physicalPaddingLeft,
        int physicalViewInsetTop,
        int physicalViewInsetRight,
        int physicalViewInsetBottom,
        int physicalViewInsetLeft,
        int systemGestureInsetTop,
        int systemGestureInsetRight,
        int systemGestureInsetBottom,
        int systemGestureInsetLeft,
        int physicalTouchSlop,
        int[] displayFeaturesBounds,
        int[] displayFeaturesType,
        int[] displayFeaturesState) {}

    @Implementation
    public void invokePlatformMessageResponseCallback(
        int responseId, ByteBuffer message, int position) {
      replies.put(responseId, message);
    }

    public static SparseArray<ByteBuffer> getResponses() {
      return replies;
    }
  }

  @Implements(SurfaceView.class)
  public static class ShadowFlutterSurfaceView extends ShadowSurfaceView {
    private final FakeSurfaceHolder holder = new FakeSurfaceHolder();

    public static class FakeSurfaceHolder extends ShadowSurfaceView.FakeSurfaceHolder {
      private final Surface surface = mock(Surface.class);

      public Surface getSurface() {
        return surface;
      }

      @Implementation
      public void addCallback(SurfaceHolder.Callback callback) {
        callback.surfaceCreated(this);
      }
    }

    public ShadowFlutterSurfaceView() {}

    @Implementation
    public SurfaceHolder getHolder() {
      return holder;
    }
  }

  /**
   * Like {@link ShadowFlutterJNI}, but runs the real {@link FlutterJNI#onSurfaceCreated} and {@link
   * FlutterJNI#onSurfaceDestroyed} and stubs only the native calls beneath them.
   */
  @Implements(FlutterJNI.class)
  public static class ShadowFlutterJNIWithSurfaceLifecycle {
    public ShadowFlutterJNIWithSurfaceLifecycle() {}

    @Implementation
    public void updateHybridCompositionState(
        boolean hcViewsAlive,
        boolean synchronizeToNativeViewHierarchy,
        boolean rootSurfaceTransparent) {}

    @Implementation
    public boolean getIsSoftwareRenderingEnabled() {
      return false;
    }

    @Implementation
    public long performNativeAttach(FlutterJNI flutterJNI) {
      return 1;
    }

    @Implementation
    public void dispatchPlatformMessage(
        String channel, ByteBuffer message, int position, int responseId) {}

    @Implementation
    protected void nativeSurfaceCreated(long nativeShellHolderId, Surface surface) {}

    @Implementation
    protected void nativeSurfaceDestroyed(long nativeShellHolderId) {}

    @Implementation
    public void setViewportMetrics(
        float devicePixelRatio,
        int physicalWidth,
        int physicalHeight,
        int physicalPaddingTop,
        int physicalPaddingRight,
        int physicalPaddingBottom,
        int physicalPaddingLeft,
        int physicalViewInsetTop,
        int physicalViewInsetRight,
        int physicalViewInsetBottom,
        int physicalViewInsetLeft,
        int systemGestureInsetTop,
        int systemGestureInsetRight,
        int systemGestureInsetBottom,
        int systemGestureInsetLeft,
        int physicalTouchSlop,
        int[] displayFeaturesBounds,
        int[] displayFeaturesType,
        int[] displayFeaturesState) {}

    @Implementation
    public void invokePlatformMessageResponseCallback(
        int responseId, ByteBuffer message, int position) {}
  }

  /** A {@link SurfaceView} shadow whose surface a test can destroy and create again. */
  @Implements(SurfaceView.class)
  public static class ShadowSurfaceViewWithLifecycle extends ShadowSurfaceView {
    private final LifecycleSurfaceHolder holder = new LifecycleSurfaceHolder();

    public static class LifecycleSurfaceHolder extends ShadowSurfaceView.FakeSurfaceHolder {
      private final Surface surface = mock(Surface.class);
      private final List<SurfaceHolder.Callback> callbacks = new ArrayList<>();

      @Override
      public Surface getSurface() {
        return surface;
      }

      @Override
      public void addCallback(SurfaceHolder.Callback callback) {
        callbacks.add(callback);
        callback.surfaceCreated(this);
      }

      void destroySurface() {
        for (SurfaceHolder.Callback callback : callbacks) {
          callback.surfaceDestroyed(this);
        }
      }

      void createSurface() {
        for (SurfaceHolder.Callback callback : callbacks) {
          callback.surfaceCreated(this);
        }
      }
    }

    public ShadowSurfaceViewWithLifecycle() {}

    @Implementation
    public SurfaceHolder getHolder() {
      return holder;
    }
  }
}
