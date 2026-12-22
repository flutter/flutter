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
import android.content.res.AssetManager;
import android.graphics.SurfaceTexture;
import android.media.Image;
import android.util.SparseArray;
import android.view.AttachedSurfaceControl;
import android.view.MotionEvent;
import android.view.Surface;
import android.view.SurfaceControl;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.widget.FrameLayout;
import androidx.annotation.NonNull;
import androidx.test.core.app.ApplicationProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.flutter.Build.API_LEVELS;
import io.flutter.BuildConfig;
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
import java.util.concurrent.BrokenBarrierException;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.Executor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.Assume;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.mockito.InOrder;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.Implementation;
import org.robolectric.annotation.Implements;
import org.robolectric.annotation.RealObject;
import org.robolectric.shadow.api.Shadow;
import org.robolectric.shadows.ShadowDialog;
import org.robolectric.shadows.ShadowLooper;
import org.robolectric.shadows.ShadowSurfaceView;

@RunWith(AndroidJUnit4.class)
public class PlatformViewsController2Test {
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
      // We have been removed from the view hierarhy before the call to dispose.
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
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void itRemovesPlatformViewBeforeDiposeIsCalled() {
    PlatformViewRegistryImpl registryImpl = new PlatformViewRegistryImpl();
    PlatformViewsController2 PlatformViewsController2 = new PlatformViewsController2();
    PlatformViewsController2.setRegistry(registryImpl);
    FlutterJNI jni = new FlutterJNI();
    attach(jni, PlatformViewsController2);
    // Get the platform view registry.
    PlatformViewRegistry registry = PlatformViewsController2.getRegistry();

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
        PlatformViewCreationRequest.createHCPPRequest(
            viewId, CountingPlatformView.VIEW_TYPE_ID, View.LAYOUT_DIRECTION_LTR, null);
    PlatformView pView = PlatformViewsController2.createFlutterPlatformView(request);
    assertTrue(pView instanceof CountingPlatformView);
    CountingPlatformView cpv = (CountingPlatformView) pView;

    PlatformViewsController2.disposePlatformView(viewId);
    assertEquals(1, cpv.disposeCalls);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void itNotifiesPlatformViewsOfEngineAttachmentAndDetachment() {
    PlatformViewRegistryImpl registryImpl = new PlatformViewRegistryImpl();
    PlatformViewsController2 PlatformViewsController2 = new PlatformViewsController2();
    PlatformViewsController2.setRegistry(registryImpl);
    FlutterJNI jni = new FlutterJNI();
    attach(jni, PlatformViewsController2);
    // Get the platform view registry.
    PlatformViewRegistry registry = PlatformViewsController2.getRegistry();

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
        PlatformViewCreationRequest.createHCPPRequest(
            viewId, CountingPlatformView.VIEW_TYPE_ID, View.LAYOUT_DIRECTION_LTR, null);

    PlatformView pView = PlatformViewsController2.createFlutterPlatformView(request);
    assertTrue(pView instanceof CountingPlatformView);
    CountingPlatformView cpv = (CountingPlatformView) pView;
    assertEquals(1, cpv.attachCalls);
    assertEquals(0, cpv.detachCalls);
    assertEquals(0, cpv.disposeCalls);
    PlatformViewsController2.detachFromView();
    assertEquals(1, cpv.attachCalls);
    assertEquals(1, cpv.detachCalls);
    assertEquals(0, cpv.disposeCalls);
    PlatformViewsController2.disposePlatformView(viewId);
  }

  @Test
  public void itUsesActionEventTypeFromFrameworkEventAsActionChanged() {
    MotionEventTracker motionEventTracker = MotionEventTracker.getInstance();
    PlatformViewRegistryImpl registryImpl = new PlatformViewRegistryImpl();
    PlatformViewsController2 PlatformViewsController2 = new PlatformViewsController2();
    PlatformViewsController2.setRegistry(registryImpl);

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
        PlatformViewsController2.toMotionEvent(
            1, // density
            frameWorkTouch);
    assertEquals(resolvedEvent.getAction(), original.getAction());
    assertNotEquals(resolvedEvent.getAction(), frameWorkTouch.action);
  }

  private MotionEvent makePlatformViewTouchAndInvokeToMotionEvent(
      PlatformViewsController2 PlatformViewsController2,
      MotionEventTracker motionEventTracker,
      MotionEvent original,
      boolean usingVirtualDisplays) {
    MotionEventTracker.MotionEventId motionEventId = motionEventTracker.track(original);

    // Construct a PlatformViewTouch.rawPointerPropertiesList by doing the inverse of
    // PlatformViewsController2.parsePointerPropertiesList.
    List<List<Integer>> pointerProperties =
        Arrays.asList(Arrays.asList(original.getPointerId(0), original.getToolType(0)));
    // Construct a PlatformViewTouch.rawPointerCoords by doing the inverse of
    // PlatformViewsController2.parsePointerCoordsList.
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

    return PlatformViewsController2.toMotionEvent(
        1, // density
        frameWorkTouchNonVd);
  }

  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void getPlatformViewById() {
    PlatformViewRegistryImpl registryImpl = new PlatformViewRegistryImpl();
    PlatformViewsController2 PlatformViewsController2 = new PlatformViewsController2();
    PlatformViewsController2.setRegistry(registryImpl);

    int platformViewId = 0;
    assertNull(PlatformViewsController2.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    PlatformViewsController2.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    attach(jni, PlatformViewsController2);

    // Simulate create call from the framework.
    createPlatformView(jni, PlatformViewsController2, platformViewId, "testType");

    assertTrue(PlatformViewsController2.initializePlatformViewIfNeeded(platformViewId));

    View resultAndroidView = PlatformViewsController2.getPlatformViewById(platformViewId);
    assertNotNull(resultAndroidView);
    assertEquals(resultAndroidView, androidView);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createPlatformViewMessage_initializesAndroidView() {
    PlatformViewRegistryImpl registryImpl = new PlatformViewRegistryImpl();
    PlatformViewsController2 PlatformViewsController2 = new PlatformViewsController2();
    PlatformViewsController2.setRegistry(registryImpl);

    int platformViewId = 0;
    assertNull(PlatformViewsController2.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mock(View.class));
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    PlatformViewsController2.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    attach(jni, PlatformViewsController2);

    // Simulate create call from the framework.
    createPlatformView(jni, PlatformViewsController2, platformViewId, "testType");
    verify(viewFactory, times(1)).create(any(), eq(platformViewId), any());
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createPlatformViewMessage_setsAndroidViewLayoutDirection() {
    PlatformViewRegistryImpl registryImpl = new PlatformViewRegistryImpl();
    PlatformViewsController2 PlatformViewsController2 = new PlatformViewsController2();
    PlatformViewsController2.setRegistry(registryImpl);

    int platformViewId = 0;
    assertNull(PlatformViewsController2.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);

    View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    PlatformViewsController2.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    attach(jni, PlatformViewsController2);

    // Simulate create call from the framework.
    createPlatformView(jni, PlatformViewsController2, platformViewId, "testType");
    verify(androidView, times(1)).setLayoutDirection(0);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createPlatformViewMessage_throwsIfViewIsNull() {
    PlatformViewRegistryImpl registryImpl = new PlatformViewRegistryImpl();
    PlatformViewsController2 PlatformViewsController2 = new PlatformViewsController2();
    PlatformViewsController2.setRegistry(registryImpl);

    int platformViewId = 0;
    assertNull(PlatformViewsController2.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(null);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    PlatformViewsController2.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    attach(jni, PlatformViewsController2);

    // Simulate create call from the framework.
    createPlatformView(jni, PlatformViewsController2, platformViewId, "testType");
    assertEquals(1, ShadowFlutterJNI.getResponses().size());

    assertFalse(PlatformViewsController2.initializePlatformViewIfNeeded(platformViewId));
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createHybridPlatformViewMessage_throwsIfViewIsNull() {
    PlatformViewRegistryImpl registryImpl = new PlatformViewRegistryImpl();
    PlatformViewsController2 PlatformViewsController2 = new PlatformViewsController2();
    PlatformViewsController2.setRegistry(registryImpl);

    int platformViewId = 0;
    assertNull(PlatformViewsController2.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(null);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    PlatformViewsController2.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    attach(jni, PlatformViewsController2);

    // Simulate create call from the framework.
    createPlatformView(jni, PlatformViewsController2, platformViewId, "testType");
    assertEquals(1, ShadowFlutterJNI.getResponses().size());

    assertFalse(PlatformViewsController2.initializePlatformViewIfNeeded(platformViewId));
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void setPlatformViewDirection_throwIfPlatformViewNotFound() {
    PlatformViewRegistryImpl registryImpl = new PlatformViewRegistryImpl();
    PlatformViewsController2 PlatformViewsController2 = new PlatformViewsController2();
    PlatformViewsController2.setRegistry(registryImpl);

    int platformViewId = 0;
    assertNull(PlatformViewsController2.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    final View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    PlatformViewsController2.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    attach(jni, PlatformViewsController2);

    verify(androidView, never()).setLayoutDirection(anyInt());

    // Simulate create call from the framework.
    createPlatformView(jni, PlatformViewsController2, platformViewId, "testType");
    assertEquals(1, ShadowFlutterJNI.getResponses().size());

    // Simulate set direction call from the framework.
    setLayoutDirection(jni, PlatformViewsController2, platformViewId, 1);
    verify(androidView, times(1)).setLayoutDirection(1);

    // The limit value of reply message will be equal to 2 if the layout direction is set
    // successfully, otherwise it will be much more than 2 due to the reply message contains
    // an error message wrapped with exception detail information.
    assertEquals(2, ShadowFlutterJNI.getResponses().get(0).limit());
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void disposeAndroidView() {
    PlatformViewRegistryImpl registryImpl = new PlatformViewRegistryImpl();
    PlatformViewsController2 PlatformViewsController2 = new PlatformViewsController2();
    PlatformViewsController2.setRegistry(registryImpl);

    int platformViewId = 0;
    assertNull(PlatformViewsController2.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);

    Context context = ApplicationProvider.getApplicationContext();
    View androidView = new View(context);

    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    PlatformViewsController2.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    attach(jni, PlatformViewsController2);

    // Simulate create call from the framework.
    createPlatformView(jni, PlatformViewsController2, platformViewId, "testType");
    assertTrue(PlatformViewsController2.initializePlatformViewIfNeeded(platformViewId));

    assertNotNull(androidView.getParent());
    assertTrue(androidView.getParent() instanceof FlutterMutatorView);

    // Simulate dispose call from the framework.
    disposePlatformView(jni, PlatformViewsController2, platformViewId);
    assertNull(androidView.getParent());

    // Simulate create call from the framework.
    createPlatformView(jni, PlatformViewsController2, platformViewId, "testType");
    assertTrue(PlatformViewsController2.initializePlatformViewIfNeeded(platformViewId));

    assertNotNull(androidView.getParent());
    assertTrue(androidView.getParent() instanceof FlutterMutatorView);
    verify(platformView, times(1)).dispose();
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void disposeNullAndroidView() {
    PlatformViewRegistryImpl registryImpl = new PlatformViewRegistryImpl();
    PlatformViewsController2 PlatformViewsController2 = new PlatformViewsController2();
    PlatformViewsController2.setRegistry(registryImpl);

    int platformViewId = 0;
    assertNull(PlatformViewsController2.getPlatformViewById(platformViewId));

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);

    View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    PlatformViewsController2.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    attach(jni, PlatformViewsController2);

    // Simulate create call from the framework.
    createPlatformView(jni, PlatformViewsController2, platformViewId, "testType");
    assertTrue(PlatformViewsController2.initializePlatformViewIfNeeded(platformViewId));

    when(platformView.getView()).thenReturn(null);

    // Simulate dispose call from the framework.
    disposePlatformView(jni, PlatformViewsController2, platformViewId);
    verify(platformView, times(1)).dispose();
  }

  private static class TransactionTrackingController extends PlatformViewsController2 {
    final List<SurfaceControl.Transaction> transactions = new ArrayList<>();

    @Override
    SurfaceControl.Transaction newTransaction() {
      SurfaceControl.Transaction tx = spy(super.newTransaction());
      transactions.add(tx);
      return tx;
    }
  }

  private AttachedSurfaceControl attachToViewWithOverlay(PlatformViewsController2 controller) {
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    when(rootSurfaceControl.buildReparentTransaction(any()))
        .thenReturn(new SurfaceControl.Transaction());
    controller.attachToView(flutterView);
    controller.createOverlaySurface(100, 100);
    return rootSurfaceControl;
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void showOverlaySurfaceDefersTransactionUntilEndFrame() {
    TransactionTrackingController controller = new TransactionTrackingController();
    AttachedSurfaceControl rootSurfaceControl = attachToViewWithOverlay(controller);

    controller.onBeginFrame();
    controller.showOverlaySurface();
    assertEquals(1, controller.transactions.size());
    SurfaceControl.Transaction platformTx = controller.transactions.get(0);
    verify(platformTx, never()).apply();
    verify(platformTx, never()).close();

    controller.swapTransactions();
    controller.onEndFrame();

    verify(rootSurfaceControl, times(1))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    verify(platformTx).close();
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void overlayMutationsSharePlatformTransactionUntilSwap() {
    TransactionTrackingController controller = new TransactionTrackingController();
    attachToViewWithOverlay(controller);

    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.hideOverlaySurface();
    assertEquals(1, controller.transactions.size());
    SurfaceControl.Transaction platformTx = controller.transactions.get(0);
    verify(platformTx).setVisibility(any(SurfaceControl.class), eq(true));
    verify(platformTx).setVisibility(any(SurfaceControl.class), eq(false));

    controller.swapTransactions();

    controller.onBeginFrame();
    controller.showOverlaySurface();
    assertEquals(2, controller.transactions.size());
    assertNotSame(platformTx, controller.transactions.get(1));
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createTransactionIsolatesRasterSubmissionsRegardlessOfCallingThread() {
    TransactionTrackingController controller = new TransactionTrackingController();
    AttachedSurfaceControl rootSurfaceControl = attachToViewWithOverlay(controller);
    controller.onBeginFrame();
    controller.showOverlaySurface();
    SurfaceControl.Transaction platformTx = controller.transactions.get(0);

    // The JNI entry point always creates raster transactions, even on this test's main thread.
    SurfaceControl.Transaction rasterTx1 = createAndPublishRasterTransaction(controller);
    SurfaceControl.Transaction rasterTx2 = createAndPublishRasterTransaction(controller);
    assertNotSame(platformTx, rasterTx1);
    assertNotSame(platformTx, rasterTx2);
    assertNotSame(rasterTx1, rasterTx2);

    controller.sealFrameTransactions();
    controller.swapTransactions();
    controller.onEndFrame();

    verify(rootSurfaceControl, times(1))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    verify(platformTx).close();
    verify(rasterTx1, never()).close();
    verify(rasterTx2, never()).close();
  }

  /** How the controller discards a frame while a producer still holds its raster transaction. */
  private enum FrameDiscard {
    /** Drop an active frame by swapping again, as a skipped onEndFrame() would. */
    SWAP_AGAIN,
    /** Detach the view before the transaction is swapped into the active list. */
    DETACH_BEFORE_SWAP,
    /** Run the frame that was posted from the raster thread just before the detach. */
    DETACH_THEN_END_FRAME
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void swapTransactionsDoesNotCloseRasterTransactionInUse() throws Exception {
    assertRasterTransactionInUseIsNotClosed(FrameDiscard.SWAP_AGAIN);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void detachFromViewDoesNotCloseRasterTransactionInUse() throws Exception {
    assertRasterTransactionInUseIsNotClosed(FrameDiscard.DETACH_BEFORE_SWAP);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void onEndFrameDoesNotCloseRasterTransactionInUseAfterDetach() throws Exception {
    assertRasterTransactionInUseIsNotClosed(FrameDiscard.DETACH_THEN_END_FRAME);
  }

  private void assertRasterTransactionInUseIsNotClosed(FrameDiscard discard) throws Exception {
    final SurfaceControl.Transaction rasterTx = spy(new SurfaceControl.Transaction());
    PlatformViewsController2 controller =
        new PlatformViewsController2() {
          @Override
          SurfaceControl.Transaction newTransaction() {
            return rasterTx;
          }
        };
    controller.setRegistry(new PlatformViewRegistryImpl());

    FlutterView flutterView = mock(FlutterView.class);
    controller.attachToView(flutterView);

    final CountDownLatch published = new CountDownLatch(1);
    final CountDownLatch releaseProducer = new CountDownLatch(1);
    final AtomicReference<Throwable> producerFailure = new AtomicReference<>();
    Thread rasterThread =
        new Thread(
            () -> {
              try {
                SurfaceControl.Transaction tx = createAndPublishRasterTransaction(controller);
                controller.sealFrameTransactions();
                published.countDown();
                // Model native code retaining the borrowed transaction after publishing it.
                if (!releaseProducer.await(10, TimeUnit.SECONDS)) {
                  throw new AssertionError("Platform thread did not release the producer");
                }
                verify(tx, never()).close();
              } catch (Throwable t) {
                producerFailure.set(t);
              }
            });
    rasterThread.setDaemon(true);
    rasterThread.start();
    try {
      assertTrue("Producer did not publish a transaction", published.await(10, TimeUnit.SECONDS));
      switch (discard) {
        case SWAP_AGAIN:
          controller.swapTransactions();
          controller.swapTransactions();
          break;
        case DETACH_BEFORE_SWAP:
          controller.detachFromView();
          break;
        case DETACH_THEN_END_FRAME:
          controller.swapTransactions();
          controller.detachFromView();
          controller.onEndFrame();
          break;
      }
      verify(rasterTx, never()).close();
    } finally {
      releaseProducer.countDown();
      rasterThread.join(10000);
    }
    assertFalse("Producer did not terminate", rasterThread.isAlive());
    if (producerFailure.get() != null) {
      throw new AssertionError("Raster producer failed", producerFailure.get());
    }
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void onEndFrameUsesSeparateMergeDestinationForRasterOnlyFrame() {
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    controller.attachToView(flutterView);

    SurfaceControl.Transaction rasterTx = createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();

    controller.swapTransactions();
    controller.onEndFrame();

    verify(rootSurfaceControl).applyTransactionOnDraw(argThat(tx -> tx != null && tx != rasterTx));
    verify(flutterView).invalidate();
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowRecordingTransaction.class
      })
  public void rasterTransactionIsNotMergedUntilPublishedThroughFlutterJNI() {
    ShadowRecordingTransaction.reset();
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI jni = new FlutterJNI();
    jni.setPlatformViewsController2(controller);
    FlutterView flutterView = mock(FlutterView.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(mock(AttachedSurfaceControl.class));
    controller.attachToView(flutterView);

    // The raster thread creates the transaction, then keeps writing into it natively.
    SurfaceControl.Transaction rasterTx = jni.createUnpublishedTransaction();

    // A frame that ends while those writes are in flight must not merge it.
    jni.sealFrameTransactions();
    controller.swapTransactions();
    controller.onEndFrame();
    assertTrue(ShadowRecordingTransaction.merged.isEmpty());

    // Once the raster thread publishes it, the next frame merges it.
    jni.publishTransaction(rasterTx);
    jni.sealFrameTransactions();
    controller.swapTransactions();
    controller.onEndFrame();
    assertEquals(Arrays.asList(rasterTx), ShadowRecordingTransaction.merged);
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowRecordingTransaction.class
      })
  public void swapTransactionsConsumesOneSealedRasterFrameAtATime() {
    ShadowRecordingTransaction.reset();
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI jni = new FlutterJNI();
    jni.setPlatformViewsController2(controller);
    FlutterView flutterView = mock(FlutterView.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(mock(AttachedSurfaceControl.class));
    controller.attachToView(flutterView);

    // Frame 1 publishes its overlay and main transactions and seals the frame before posting its
    // platform-thread task.
    SurfaceControl.Transaction frame1OverlayTx = createAndPublishRasterTransaction(controller);
    SurfaceControl.Transaction frame1MainTx = createAndPublishRasterTransaction(controller);
    jni.sealFrameTransactions();

    // Before frame 1's platform task runs swapTransactions(), the raster thread begins frame 2 and
    // publishes its overlay transaction without sealing frame 2 yet.
    SurfaceControl.Transaction frame2OverlayTx = createAndPublishRasterTransaction(controller);

    controller.swapTransactions();
    controller.onEndFrame();
    assertEquals(Arrays.asList(frame1OverlayTx, frame1MainTx), ShadowRecordingTransaction.merged);

    // Frame 2 finishes and seals, and frame 3 also finishes and seals before frame 2's platform
    // task runs swapTransactions().
    ShadowRecordingTransaction.reset();
    SurfaceControl.Transaction frame2MainTx = createAndPublishRasterTransaction(controller);
    jni.sealFrameTransactions();
    SurfaceControl.Transaction frame3OverlayTx = createAndPublishRasterTransaction(controller);
    SurfaceControl.Transaction frame3MainTx = createAndPublishRasterTransaction(controller);
    jni.sealFrameTransactions();

    controller.swapTransactions();
    controller.onEndFrame();
    assertEquals(Arrays.asList(frame2OverlayTx, frame2MainTx), ShadowRecordingTransaction.merged);

    ShadowRecordingTransaction.reset();
    controller.swapTransactions();
    controller.onEndFrame();
    assertEquals(Arrays.asList(frame3OverlayTx, frame3MainTx), ShadowRecordingTransaction.merged);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void swapTransactionsClosesDiscardedPlatformTransaction() {
    TransactionTrackingController controller = new TransactionTrackingController();
    attachToViewWithOverlay(controller);
    controller.onBeginFrame();
    controller.showOverlaySurface();
    // Defensive coverage: production calls onEndFrame() between swaps.
    controller.swapTransactions();
    controller.swapTransactions();

    verify(controller.transactions.get(0)).close();
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void detachFromViewClosesPlatformTransactions() {
    TransactionTrackingController controller = new TransactionTrackingController();
    attachToViewWithOverlay(controller);

    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.swapTransactions();
    // The active transaction from the frame above and a pending one from the frame that never
    // reached onEndFrame().
    controller.onBeginFrame();
    controller.showOverlaySurface();
    assertEquals(2, controller.transactions.size());

    controller.detachFromView();

    // Both target the overlay SurfaceControl that detachFromView() just released.
    verify(controller.transactions.get(0)).close();
    verify(controller.transactions.get(1)).close();
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void overlayMutationOutsideOfAFrameThrowsInDebug() {
    // Release builds only log the problem.
    Assume.assumeTrue(BuildConfig.DEBUG);
    TransactionTrackingController controller = new TransactionTrackingController();
    attachToViewWithOverlay(controller);

    // Nothing would apply a transaction recorded outside of a frame until some later frame goes
    // through the platform thread, which the engine only does when View state is expected to
    // change.
    assertThrows(IllegalStateException.class, controller::showOverlaySurface);
    assertThrows(IllegalStateException.class, controller::hideOverlaySurface);
    assertEquals(0, controller.transactions.size());
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void overlayMutationsAreAcceptedBetweenBeginFrameAndSwapOnly() {
    Assume.assumeTrue(BuildConfig.DEBUG);
    TransactionTrackingController controller = new TransactionTrackingController();
    attachToViewWithOverlay(controller);

    controller.onBeginFrame();
    controller.showOverlaySurface();
    assertEquals(1, controller.transactions.size());
    controller.swapTransactions();

    // The swap handed the pending transaction over to onEndFrame(); a mutation recorded now would
    // only be picked up by a later frame.
    assertThrows(IllegalStateException.class, controller::hideOverlaySurface);
    controller.onEndFrame();
    assertThrows(IllegalStateException.class, controller::hideOverlaySurface);
    assertEquals(1, controller.transactions.size());

    controller.onBeginFrame();
    controller.hideOverlaySurface();
    assertEquals(2, controller.transactions.size());
  }

  /**
   * Detects list corruption that causes merge(null) and a JNI abort.
   *
   * <p>Detection is probabilistic and excludes native writes after publication. Barrier timeouts
   * skip the run, so this does not test liveness.
   */
  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createTransactionIsSafeWhenRasterAndPlatformThreadsRaceOnFrames() throws Exception {
    final PlatformViewsController2 controller = new PlatformViewsController2();
    attachToViewWithOverlay(controller);

    final int rasterThreadCount = 4;
    // Larger batches increase the opportunity for add() to overlap clear()/addAll().
    final int presentsPerRound = 64;
    final int rounds = 300;
    final long timeoutMs = 30000;

    // Start producers and the frame swap together each round to encourage overlap.
    final CyclicBarrier roundStart = new CyclicBarrier(rasterThreadCount + 1);
    // Product failures take precedence over harness skips.
    final AtomicReference<Throwable> raceFailure = new AtomicReference<>();
    final AtomicReference<Throwable> harnessFailure = new AtomicReference<>();
    final AtomicBoolean running = new AtomicBoolean(true);
    final List<Thread> rasterThreads = new ArrayList<>();

    for (int i = 0; i < rasterThreadCount; i++) {
      final Thread rasterThread =
          new Thread(
              () -> {
                try {
                  for (int round = 0; round < rounds && running.get(); round++) {
                    roundStart.await(timeoutMs, TimeUnit.MILLISECONDS);
                    for (int present = 0; present < presentsPerRound; present++) {
                      createAndPublishRasterTransaction(controller);
                    }
                    controller.sealFrameTransactions();
                  }
                } catch (TimeoutException e) {
                  harnessFailure.compareAndSet(null, e);
                } catch (BrokenBarrierException e) {
                  // The participant that stopped early recorded the cause.
                } catch (Throwable t) {
                  raceFailure.compareAndSet(null, t);
                } finally {
                  running.set(false);
                  roundStart.reset();
                }
              },
              "fake-raster-" + i);
      rasterThread.setDaemon(true);
      rasterThreads.add(rasterThread);
      rasterThread.start();
    }

    try {
      for (int round = 0; round < rounds; round++) {
        roundStart.await(timeoutMs, TimeUnit.MILLISECONDS);

        controller.onBeginFrame();
        controller.showOverlaySurface();
        controller.hideOverlaySurface();

        controller.swapTransactions();
        controller.onEndFrame();
      }
    } catch (TimeoutException | BrokenBarrierException e) {
      harnessFailure.compareAndSet(null, e);
    } catch (Throwable t) {
      raceFailure.compareAndSet(null, t);
    } finally {
      running.set(false);
      for (Thread rasterThread : rasterThreads) {
        // Repeat resets in case a producer enters await() after an earlier reset.
        for (int attempt = 0; attempt < 500 && rasterThread.isAlive(); attempt++) {
          roundStart.reset();
          rasterThread.join(10);
        }
        if (rasterThread.isAlive()) {
          raceFailure.compareAndSet(
              null, new AssertionError(rasterThread.getName() + " did not terminate"));
        }
      }
    }

    if (raceFailure.get() != null) {
      throw new AssertionError("Concurrent transaction processing failed.", raceFailure.get());
    }
    Assume.assumeNoException(
        "Stress run interrupted by a barrier failure; transaction failures are reported above.",
        harnessFailure.get());
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void onEndFrameIsANoopAfterDetachFromView() {
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());

    FlutterView mockFlutterView = mock(FlutterView.class);
    AttachedSurfaceControl mockAttachedSurfaceControl = mock(AttachedSurfaceControl.class);
    when(mockFlutterView.getRootSurfaceControl()).thenReturn(mockAttachedSurfaceControl);

    controller.attachToView(mockFlutterView);
    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.swapTransactions();
    controller.detachFromView();

    // onEndFrame is posted from the raster thread, so it can run after the view was detached.
    // It must not throw: the JNI caller turns a pending exception into an abort.
    controller.onEndFrame();

    verify(mockAttachedSurfaceControl, never())
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void onEndFrameIsANoopWhenFlutterViewHasNoRootSurfaceControl() {
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());

    // getRootSurfaceControl() returns null while the view is not attached to a window.
    FlutterView mockFlutterView = mock(FlutterView.class);
    when(mockFlutterView.getRootSurfaceControl()).thenReturn(null);

    controller.attachToView(mockFlutterView);
    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.swapTransactions();

    controller.onEndFrame();

    verify(mockFlutterView, never()).invalidate();
  }

  @Test
  @Config(shadows = {ShadowPlatformTaskQueue.class, ShadowTransactionCommittedListeners.class})
  public void onEndFrameReportsCommitOnlyAfterTheFrameTransactionIsCommitted() {
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    // applyTransactionOnDraw() merges the transaction into ViewRootImpl's own, which carries
    // listeners along only if they were already registered. Record what is registered at that
    // moment.
    AtomicReference<ShadowTransactionCommittedListeners> listenersAtApply = new AtomicReference<>();
    doAnswer(
            invocation -> {
              SurfaceControl.Transaction tx = invocation.getArgument(0);
              listenersAtApply.set(Shadow.extract(tx));
              return null;
            })
        .when(rootSurfaceControl)
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    controller.attachToView(flutterView);

    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.swapTransactions();
    controller.onEndFrame();

    verify(rootSurfaceControl).applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    assertNotNull(listenersAtApply.get());
    assertEquals(1, listenersAtApply.get().listeners.size());
    // Handing the transaction to ViewRootImpl is not a commit.
    verify(mockJNI, never()).onEndFrameTransactionCommitted(anyInt());

    listenersAtApply.get().fireAll();
    // The callback hops to the main looper before reaching FlutterJNI.
    verify(mockJNI, never()).onEndFrameTransactionCommitted(anyInt());
    shadowMainLooper().idle();
    verify(mockJNI, times(1)).onEndFrameTransactionCommitted(1);
  }

  @Test
  @Config(shadows = {ShadowPlatformTaskQueue.class})
  public void onEndFrameReportsCommitImmediatelyWhenThereIsNoRootSurfaceControl() {
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView flutterView = mock(FlutterView.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(null);
    controller.attachToView(flutterView);

    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.swapTransactions();
    controller.onEndFrame();

    // The transaction was closed without being applied, so nothing will ever commit it. The
    // engine must not be left waiting for it.
    verify(mockJNI, times(1)).onEndFrameTransactionCommitted(1);
  }

  @Test
  @Config(shadows = {ShadowPlatformTaskQueue.class})
  public void onEndFrameReportsCommitImmediatelyAfterDetachFromView() {
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    controller.attachToView(flutterView);

    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.swapTransactions();
    // The platform task that ends the frame can run after the view detached.
    controller.detachFromView();
    controller.onEndFrame();

    verify(rootSurfaceControl, never())
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    verify(mockJNI, times(1)).onEndFrameTransactionCommitted(1);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void itInformsMutatorViewWhenGestureIsRejected() {
    PlatformViewRegistryImpl registryImpl = new PlatformViewRegistryImpl();
    PlatformViewsController2 platformViewsController = new PlatformViewsController2();
    platformViewsController.setRegistry(registryImpl);

    int platformViewId = 0;
    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    View androidView = mock(View.class);
    when(platformView.getView()).thenReturn(androidView);
    when(viewFactory.create(any(), eq(platformViewId), any())).thenReturn(platformView);
    platformViewsController.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    attach(jni, platformViewsController);

    createPlatformView(jni, platformViewsController, platformViewId, "testType");

    assertTrue(platformViewsController.initializePlatformViewIfNeeded(platformViewId));

    FlutterMutatorView parentView = platformViewsController.getPlatformViewParent(platformViewId);
    assertNotNull(parentView);
    assertFalse(parentView.getFlutterWonGesture());

    // Without active gesture, rejectGesture has no effect.
    rejectGesturePlatformView(jni, platformViewsController, platformViewId, 100L);
    assertFalse(parentView.getFlutterWonGesture());

    // Start active gesture with downTime 100.
    final MotionEvent downEvent =
        MotionEvent.obtain(100, 100, MotionEvent.ACTION_DOWN, 0.0f, 0.0f, 0);
    final MotionEventTracker.MotionEventId eventId =
        MotionEventTracker.getInstance().track(downEvent);
    parentView.onTouchEvent(downEvent);

    // Mismatched gestureId does not set flutterWonGesture.
    rejectGesturePlatformView(jni, platformViewsController, platformViewId, 99999L);
    assertFalse(parentView.getFlutterWonGesture());

    // Matching gestureId sets flutterWonGesture.
    rejectGesturePlatformView(jni, platformViewsController, platformViewId, eventId.getId());
    assertTrue(parentView.getFlutterWonGesture());
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowRecordingTransaction.class
      })
  public void onEndFrame_defersSecondFrameUntilChoreographerTraversalCompletes() {
    ShadowRecordingTransaction.reset();
    PlatformViewsController2 controller =
        new PlatformViewsController2() {
          @Override
          boolean shouldDeferUntilNextTraversal() {
            return true;
          }
        };
    controller.setRegistry(new PlatformViewRegistryImpl());

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    when(viewFactory.create(any(), anyInt(), any()))
        .thenAnswer(
            invocation -> {
              PlatformView pv = mock(PlatformView.class);
              when(pv.getView()).thenReturn(new View(ApplicationProvider.getApplicationContext()));
              return pv;
            });
    controller.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    FlutterView flutterView = spy(attach(jni, controller));
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    doReturn(rootSurfaceControl).when(flutterView).getRootSurfaceControl();
    controller.attachToView(flutterView);

    createPlatformView(jni, controller, 1, "testType");

    // Frame 1 stages y = 10 and rasterTx1 immediately for the upcoming Choreographer traversal.
    FlutterMutatorsStack stack1 = new FlutterMutatorsStack();
    stack1.pushTransform(new float[] {1, 0, 0, 0, 1, 10, 0, 0, 1});
    SurfaceControl.Transaction rasterTx1 = createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.onDisplayPlatformView(1, 0, 10, 50, 50, 50, 50, stack1);
    controller.swapTransactions();
    controller.onEndFrame();

    FlutterMutatorView parent = controller.getPlatformViewParent(1);
    assertEquals(10, ((FrameLayout.LayoutParams) parent.getLayoutParams()).topMargin);
    verify(rootSurfaceControl, times(1))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    assertEquals(Arrays.asList(rasterTx1), ShadowRecordingTransaction.merged);

    // Frame 2 arrives on the UI thread before Choreographer.doFrame() draws Frame 1.
    // It must be held in queuedFrame so Frame 1 is not overwritten before being drawn.
    ShadowRecordingTransaction.reset();
    FlutterMutatorsStack stack2 = new FlutterMutatorsStack();
    stack2.pushTransform(new float[] {1, 0, 0, 0, 1, 30, 0, 0, 1});
    SurfaceControl.Transaction rasterTx2 = createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.onDisplayPlatformView(1, 0, 30, 50, 50, 50, 50, stack2);
    controller.swapTransactions();
    controller.onEndFrame();

    assertEquals(10, ((FrameLayout.LayoutParams) parent.getLayoutParams()).topMargin);
    verify(rootSurfaceControl, times(1))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    assertTrue(ShadowRecordingTransaction.merged.isEmpty());

    // Once the Choreographer frame and post-traversal callback run, Frame 2 is staged for the
    // next VSync.
    ShadowLooper.idleMainLooper();

    assertEquals(30, ((FrameLayout.LayoutParams) parent.getLayoutParams()).topMargin);
    verify(rootSurfaceControl, times(2))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    assertEquals(Arrays.asList(rasterTx2), ShadowRecordingTransaction.merged);
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowRecordingTransaction.class
      })
  public void onEndFrame_stagesNextFrameImmediatelyWhenNativePollRunsAfterChoreographerCallback() {
    ShadowRecordingTransaction.reset();
    PlatformViewsController2 controller =
        new PlatformViewsController2() {
          @Override
          boolean shouldDeferUntilNextTraversal() {
            return true;
          }
        };
    controller.setRegistry(new PlatformViewRegistryImpl());

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    when(viewFactory.create(any(), anyInt(), any()))
        .thenAnswer(
            invocation -> {
              PlatformView pv = mock(PlatformView.class);
              when(pv.getView()).thenReturn(new View(ApplicationProvider.getApplicationContext()));
              return pv;
            });
    controller.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    FlutterView flutterView = spy(attach(jni, controller));
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    doReturn(rootSurfaceControl).when(flutterView).getRootSurfaceControl();
    controller.attachToView(flutterView);

    createPlatformView(jni, controller, 1, "testType");

    // Frame 1 stages y = 10 and registers traversalFrameCallback on Choreographer.
    FlutterMutatorsStack stack1 = new FlutterMutatorsStack();
    stack1.pushTransform(new float[] {1, 0, 0, 0, 1, 10, 0, 0, 1});
    SurfaceControl.Transaction rasterTx1 = createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.onDisplayPlatformView(1, 0, 10, 50, 50, 50, 50, stack1);
    controller.swapTransactions();
    controller.onEndFrame();

    // Run only the scheduled Choreographer frame callback (traversalFrameCallback) without
    // draining the newly-posted Handler message (traversalCompleteRunnable) yet, simulating
    // MessageLoopAndroid running inside MessageQueue.nativePollOnce() right after doFrame().
    ShadowLooper.shadowMainLooper().runOneTask();

    // Now simulate Frame 2 arriving from nativePollOnce() BEFORE traversalCompleteRunnable runs.
    ShadowRecordingTransaction.reset();
    FlutterMutatorsStack stack2 = new FlutterMutatorsStack();
    stack2.pushTransform(new float[] {1, 0, 0, 0, 1, 25, 0, 0, 1});
    SurfaceControl.Transaction rasterTx2 = createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.onDisplayPlatformView(1, 0, 25, 50, 50, 50, 50, stack2);
    controller.swapTransactions();
    controller.onEndFrame();

    // Frame 2 must be staged immediately rather than trapped in queuedFrame.
    FlutterMutatorView parent = controller.getPlatformViewParent(1);
    assertEquals(25, ((FrameLayout.LayoutParams) parent.getLayoutParams()).topMargin);
    verify(rootSurfaceControl, times(2))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    assertEquals(Arrays.asList(rasterTx2), ShadowRecordingTransaction.merged);

    ShadowLooper.idleMainLooper();
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowTransactionCommittedListeners.class
      })
  public void onEndFrame_coalescedQueuedFramesReportFullCountAndReplayOverlayOps() {
    PlatformViewsController2 controller =
        new PlatformViewsController2() {
          @Override
          boolean shouldDeferUntilNextTraversal() {
            return true;
          }
        };
    controller.setRegistry(new PlatformViewRegistryImpl());

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    when(viewFactory.create(any(), anyInt(), any()))
        .thenAnswer(
            invocation -> {
              PlatformView pv = mock(PlatformView.class);
              when(pv.getView()).thenReturn(new View(ApplicationProvider.getApplicationContext()));
              return pv;
            });
    controller.getRegistry().registerViewFactory("testType", viewFactory);

    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);
    FlutterView flutterView = spy(new FlutterView(ApplicationProvider.getApplicationContext()));
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    doReturn(rootSurfaceControl).when(flutterView).getRootSurfaceControl();
    when(rootSurfaceControl.buildReparentTransaction(any()))
        .thenReturn(new SurfaceControl.Transaction());
    List<ShadowTransactionCommittedListeners> appliedListeners = new ArrayList<>();
    doAnswer(
            invocation -> {
              SurfaceControl.Transaction tx = invocation.getArgument(0);
              appliedListeners.add(Shadow.extract(tx));
              return null;
            })
        .when(rootSurfaceControl)
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    controller.attach(ApplicationProvider.getApplicationContext(), mock(DartExecutor.class));
    controller.attachToView(flutterView);
    controller.createOverlaySurface(1080, 2400);
    controller.createFlutterPlatformView(
        PlatformViewCreationRequest.createHCPPRequest(
            1, "testType", View.LAYOUT_DIRECTION_LTR, null));

    // Frame 1 stages immediately and sets frameStagedForTraversal.
    FlutterMutatorsStack stack1 = new FlutterMutatorsStack();
    stack1.pushTransform(new float[] {1, 0, 0, 0, 1, 10, 0, 0, 1});
    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.onDisplayPlatformView(1, 0, 10, 50, 50, 50, 50, stack1);
    controller.swapTransactions();
    controller.onEndFrame();
    assertEquals(1, appliedListeners.size());

    // Frames 2 and 3 arrive before traversal and coalesce into queuedFrame (frameCount == 2),
    // including deferred overlay mutations that invoke platformTransaction() during replay.
    FlutterMutatorsStack stack2 = new FlutterMutatorsStack();
    stack2.pushTransform(new float[] {1, 0, 0, 0, 1, 20, 0, 0, 1});
    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.hideOverlaySurface();
    controller.onDisplayPlatformView(1, 0, 20, 50, 50, 50, 50, stack2);
    controller.swapTransactions();
    controller.onEndFrame();

    FlutterMutatorsStack stack3 = new FlutterMutatorsStack();
    stack3.pushTransform(new float[] {1, 0, 0, 0, 1, 30, 0, 0, 1});
    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.onDisplayPlatformView(1, 0, 30, 50, 50, 50, 50, stack3);
    controller.swapTransactions();
    controller.onEndFrame();

    assertEquals(1, appliedListeners.size());
    verify(mockJNI, never()).onEndFrameTransactionCommitted(anyInt());

    // Frame 1 commits, and Choreographer completes traversal: onTraversalComplete() replays the
    // deferred overlay and view ops without tripping frameInProgress and stages the coalesced
    // batch (count == 2).
    appliedListeners.get(0).fireAll();
    shadowMainLooper().idle();

    verify(mockJNI, times(1)).onEndFrameTransactionCommitted(1);
    assertEquals(2, appliedListeners.size());
    FlutterMutatorView parent = controller.getPlatformViewParent(1);
    assertEquals(30, ((FrameLayout.LayoutParams) parent.getLayoutParams()).topMargin);

    // Committing the single coalesced transaction reports both coalesced frames (count == 2).
    appliedListeners.get(1).fireAll();
    shadowMainLooper().idle();
    verify(mockJNI, times(1)).onEndFrameTransactionCommitted(2);
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowTransactionCommittedListeners.class
      })
  public void detachFromView_reportsDroppedQueuedFrameCountWhileKeepingStagedFrameGuarded() {
    PlatformViewsController2 controller =
        new PlatformViewsController2() {
          @Override
          boolean shouldDeferUntilNextTraversal() {
            return true;
          }
        };
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    List<ShadowTransactionCommittedListeners> appliedListeners = new ArrayList<>();
    doAnswer(
            invocation -> {
              SurfaceControl.Transaction tx = invocation.getArgument(0);
              appliedListeners.add(Shadow.extract(tx));
              return null;
            })
        .when(rootSurfaceControl)
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    controller.attachToView(flutterView);

    // Frame 1 is staged on ViewRootImpl.
    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.swapTransactions();
    controller.onEndFrame();
    assertEquals(1, appliedListeners.size());

    // Frames 2 and 3 coalesce into queuedFrame before traversal completes.
    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.swapTransactions();
    controller.onEndFrame();

    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.swapTransactions();
    controller.onEndFrame();

    verify(mockJNI, never()).onEndFrameTransactionCommitted(anyInt());

    // Detaching discards queuedFrame and must immediately report the 2 dropped frames, while
    // leaving Frame 1 uncommitted until ViewRootImpl's committed listener fires.
    controller.detachFromView();
    verify(mockJNI, times(1)).onEndFrameTransactionCommitted(2);
    verify(mockJNI, never()).onEndFrameTransactionCommitted(1);

    // Frame 1's ViewRootImpl transaction subsequently commits.
    appliedListeners.get(0).fireAll();
    shadowMainLooper().idle();
    verify(mockJNI, times(1)).onEndFrameTransactionCommitted(1);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void onTraversalComplete_replaysDeferredOverlayOpsDuringSyncNativePollFlush() {
    PlatformViewsController2 controller =
        new PlatformViewsController2() {
          @Override
          boolean shouldDeferUntilNextTraversal() {
            return true;
          }
        };
    AttachedSurfaceControl rootSurfaceControl = attachToViewWithOverlay(controller);

    // Frame 1 stages for traversal.
    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.swapTransactions();
    controller.onEndFrame();

    // Frame 2 queues a deferred overlay mutation (calls platformTransaction() on replay).
    controller.onBeginFrame();
    controller.hideOverlaySurface();
    controller.swapTransactions();
    controller.onEndFrame();
    verify(rootSurfaceControl, times(1))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));

    // Fire only traversalFrameCallback (simulating nativePollOnce running before
    // traversalCompleteRunnable).
    shadowMainLooper().runOneTask();

    // Frame 3 begins: onBeginFrame() flushes the completed traversal synchronously, replaying
    // Frame 2's hideOverlaySurface() without tripping frameInProgress, and then leaves
    // frameInProgress open for Frame 3's own showOverlaySurface().
    controller.onBeginFrame();
    verify(rootSurfaceControl, times(2))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    controller.showOverlaySurface();
    controller.swapTransactions();
    if (BuildConfig.DEBUG) {
      assertThrows(IllegalStateException.class, controller::hideOverlaySurface);
    }
    controller.onEndFrame();

    shadowMainLooper().idle();
    verify(rootSurfaceControl, times(3))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void outOfFrameMutatorsThrowInDebugWhileFrameStagedForTraversal() {
    Assume.assumeTrue(BuildConfig.DEBUG);
    PlatformViewsController2 controller =
        new PlatformViewsController2() {
          @Override
          boolean shouldDeferUntilNextTraversal() {
            return true;
          }
        };
    AttachedSurfaceControl rootSurfaceControl = attachToViewWithOverlay(controller);

    // Stage Frame 1 so frameStagedForTraversal is true and frameInProgress is false.
    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.swapTransactions();
    controller.onEndFrame();
    verify(rootSurfaceControl, times(1))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));

    // Out-of-frame mutations must not silently queue into pendingViewOps.
    assertThrows(IllegalStateException.class, controller::showOverlaySurface);
    assertThrows(IllegalStateException.class, controller::hideOverlaySurface);
    assertThrows(
        IllegalStateException.class,
        () ->
            controller.onDisplayPlatformView(1, 0, 0, 50, 50, 50, 50, new FlutterMutatorsStack()));
    assertThrows(IllegalStateException.class, () -> controller.hidePlatformView(1));

    // Completing traversal must not stage any extra frame.
    shadowMainLooper().idle();
    verify(rootSurfaceControl, times(1))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
  }

  @Test
  @Config(minSdk = API_LEVELS.API_34)
  public void surfaceCreated_appliesClipDirectlyViaApplyTransactionOnDraw() {
    SurfaceControl.Transaction mockTx = mock(SurfaceControl.Transaction.class);
    when(mockTx.setAlpha(any(), anyFloat())).thenReturn(mockTx);
    when(mockTx.setCrop(any(), any())).thenReturn(mockTx);

    PlatformViewsController2 controller =
        new PlatformViewsController2() {
          @Override
          SurfaceControl.Transaction newTransaction() {
            return mockTx;
          }
        };

    PlatformViewRegistryImpl registry = new PlatformViewRegistryImpl();
    controller.setRegistry(registry);

    SurfaceView mockSurfaceView = mock(SurfaceView.class);
    SurfaceHolder mockHolder = mock(SurfaceHolder.class);
    when(mockSurfaceView.getHolder()).thenReturn(mockHolder);
    // Initially null during onDisplayPlatformView so the callback is registered.
    when(mockSurfaceView.getSurfaceControl()).thenReturn(null);

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mockSurfaceView);
    when(viewFactory.create(any(), eq(0), any())).thenReturn(platformView);
    registry.registerViewFactory("testType", viewFactory);

    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView mockFlutterView = mock(FlutterView.class);
    AttachedSurfaceControl mockRootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(mockFlutterView.getRootSurfaceControl()).thenReturn(mockRootSurfaceControl);
    controller.attach(ApplicationProvider.getApplicationContext(), mock(DartExecutor.class));
    controller.attachToView(mockFlutterView);

    controller.createFlutterPlatformView(
        PlatformViewCreationRequest.createHCPPRequest(
            0, "testType", View.LAYOUT_DIRECTION_LTR, null));
    controller.initializePlatformViewIfNeeded(0);

    FlutterMutatorsStack stack = new FlutterMutatorsStack();
    controller.onBeginFrame();
    controller.onDisplayPlatformView(0, 10, 20, 100, 200, 100, 200, stack);
    controller.swapTransactions();

    ArgumentCaptor<SurfaceHolder.Callback> callbackCaptor =
        ArgumentCaptor.forClass(SurfaceHolder.Callback.class);
    verify(mockHolder).addCallback(callbackCaptor.capture());

    // Simulate surfaceCreated firing out-of-frame when SurfaceControl becomes valid.
    SurfaceControl mockSurfaceControl = mock(SurfaceControl.class);
    when(mockSurfaceControl.isValid()).thenReturn(true);
    when(mockSurfaceView.getSurfaceControl()).thenReturn(mockSurfaceControl);

    callbackCaptor.getValue().surfaceCreated(mockHolder);

    verify(mockTx).setAlpha(eq(mockSurfaceControl), anyFloat());
    verify(mockTx).setCrop(eq(mockSurfaceControl), any());
    verify(mockFlutterView).invalidate();
    verify(mockRootSurfaceControl).applyTransactionOnDraw(mockTx);
    verify(mockJNI).scheduleFrame();
  }

  @Test
  @Config(minSdk = API_LEVELS.API_34)
  public void surfaceCreated_ignoresDisposedPlatformViewAndRemovesCallback() {
    SurfaceControl.Transaction mockTx = mock(SurfaceControl.Transaction.class);
    PlatformViewsController2 controller =
        new PlatformViewsController2() {
          @Override
          SurfaceControl.Transaction newTransaction() {
            return mockTx;
          }
        };

    PlatformViewRegistryImpl registry = new PlatformViewRegistryImpl();
    controller.setRegistry(registry);

    SurfaceView mockSurfaceView = mock(SurfaceView.class);
    SurfaceHolder mockHolder = mock(SurfaceHolder.class);
    when(mockSurfaceView.getHolder()).thenReturn(mockHolder);
    when(mockSurfaceView.getSurfaceControl()).thenReturn(null);

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mockSurfaceView);
    when(viewFactory.create(any(), eq(0), any())).thenReturn(platformView);
    registry.registerViewFactory("testType", viewFactory);

    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView mockFlutterView = mock(FlutterView.class);
    AttachedSurfaceControl mockRootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(mockFlutterView.getRootSurfaceControl()).thenReturn(mockRootSurfaceControl);
    controller.attach(ApplicationProvider.getApplicationContext(), mock(DartExecutor.class));
    controller.attachToView(mockFlutterView);

    controller.createFlutterPlatformView(
        PlatformViewCreationRequest.createHCPPRequest(
            0, "testType", View.LAYOUT_DIRECTION_LTR, null));
    controller.initializePlatformViewIfNeeded(0);

    controller.onBeginFrame();
    controller.onDisplayPlatformView(0, 10, 20, 100, 200, 100, 200, new FlutterMutatorsStack());
    controller.swapTransactions();

    ArgumentCaptor<SurfaceHolder.Callback> callbackCaptor =
        ArgumentCaptor.forClass(SurfaceHolder.Callback.class);
    verify(mockHolder).addCallback(callbackCaptor.capture());

    // Dispose the platform view before surfaceCreated fires.
    controller.disposePlatformView(0);
    SurfaceControl mockSurfaceControl = mock(SurfaceControl.class);
    when(mockSurfaceControl.isValid()).thenReturn(true);
    when(mockSurfaceView.getSurfaceControl()).thenReturn(mockSurfaceControl);

    callbackCaptor.getValue().surfaceCreated(mockHolder);

    verify(mockHolder).removeCallback(callbackCaptor.getValue());
    verify(mockRootSurfaceControl, never()).applyTransactionOnDraw(any());
    verify(mockTx, never()).apply();
    verify(mockJNI, never()).scheduleFrame();
  }

  @Test
  @Config(minSdk = API_LEVELS.API_34)
  public void surfaceCreated_appliesAndClosesDirectlyWhenNoRootSurfaceControl() {
    SurfaceControl.Transaction mockTx = mock(SurfaceControl.Transaction.class);
    when(mockTx.setAlpha(any(), anyFloat())).thenReturn(mockTx);
    when(mockTx.setCrop(any(), any())).thenReturn(mockTx);

    PlatformViewsController2 controller =
        new PlatformViewsController2() {
          @Override
          SurfaceControl.Transaction newTransaction() {
            return mockTx;
          }
        };

    PlatformViewRegistryImpl registry = new PlatformViewRegistryImpl();
    controller.setRegistry(registry);

    SurfaceView mockSurfaceView = mock(SurfaceView.class);
    SurfaceHolder mockHolder = mock(SurfaceHolder.class);
    when(mockSurfaceView.getHolder()).thenReturn(mockHolder);
    when(mockSurfaceView.getSurfaceControl()).thenReturn(null);

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(mockSurfaceView);
    when(viewFactory.create(any(), eq(0), any())).thenReturn(platformView);
    registry.registerViewFactory("testType", viewFactory);

    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView mockFlutterView = mock(FlutterView.class);
    when(mockFlutterView.getRootSurfaceControl()).thenReturn(null);
    controller.attach(ApplicationProvider.getApplicationContext(), mock(DartExecutor.class));
    controller.attachToView(mockFlutterView);

    controller.createFlutterPlatformView(
        PlatformViewCreationRequest.createHCPPRequest(
            0, "testType", View.LAYOUT_DIRECTION_LTR, null));
    controller.initializePlatformViewIfNeeded(0);

    controller.onBeginFrame();
    controller.onDisplayPlatformView(0, 10, 20, 100, 200, 100, 200, new FlutterMutatorsStack());
    controller.swapTransactions();

    ArgumentCaptor<SurfaceHolder.Callback> callbackCaptor =
        ArgumentCaptor.forClass(SurfaceHolder.Callback.class);
    verify(mockHolder).addCallback(callbackCaptor.capture());

    SurfaceControl mockSurfaceControl = mock(SurfaceControl.class);
    when(mockSurfaceControl.isValid()).thenReturn(true);
    when(mockSurfaceView.getSurfaceControl()).thenReturn(mockSurfaceControl);

    callbackCaptor.getValue().surfaceCreated(mockHolder);

    verify(mockTx).setAlpha(eq(mockSurfaceControl), anyFloat());
    verify(mockTx).setCrop(eq(mockSurfaceControl), any());
    verify(mockTx).apply();
    verify(mockTx).close();
    verify(mockJNI).scheduleFrame();
  }

  @Test
  @Config(shadows = {ShadowPlatformTaskQueue.class})
  public void detachFromView_doesNotReportCommitWhenNoQueuedFrame() {
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView flutterView = mock(FlutterView.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(mock(AttachedSurfaceControl.class));
    controller.attachToView(flutterView);

    controller.detachFromView();

    verify(mockJNI, never()).onEndFrameTransactionCommitted(anyInt());
  }

  @Test
  @Config(shadows = {ShadowPlatformTaskQueue.class, ShadowTransactionCommittedListeners.class})
  public void onTraversalComplete_reportsCoalescedCountImmediatelyWhenNoRootSurfaceControl() {
    PlatformViewsController2 controller =
        new PlatformViewsController2() {
          @Override
          boolean shouldDeferUntilNextTraversal() {
            return true;
          }
        };
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    controller.attachToView(flutterView);

    // Frame 1 stages for traversal.
    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.swapTransactions();
    controller.onEndFrame();

    // Frames 2 and 3 coalesce into queuedFrame (frameCount == 2).
    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.swapTransactions();
    controller.onEndFrame();

    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.swapTransactions();
    controller.onEndFrame();

    // Window loses its root SurfaceControl before traversal completes (without detachFromView).
    when(flutterView.getRootSurfaceControl()).thenReturn(null);
    shadowMainLooper().idle();

    verify(mockJNI, times(1)).onEndFrameTransactionCommitted(2);
  }

  @Test
  @Config(
      shadows = {
        ShadowPlatformTaskQueue.class,
        ShadowTransactionCommittedListeners.class,
      })
  public void directToPlatformDeferral_defersViewOpsAndCommitUntilDirectTransactionsCommitted() {
    PlatformViewsController2 controller = new PlatformViewsController2();
    PlatformViewRegistryImpl registry = new PlatformViewRegistryImpl();
    controller.setRegistry(registry);

    PlatformViewFactory viewFactory = mock(PlatformViewFactory.class);
    PlatformView platformView = mock(PlatformView.class);
    when(platformView.getView()).thenReturn(new View(ApplicationProvider.getApplicationContext()));
    when(viewFactory.create(any(), eq(0), any())).thenReturn(platformView);
    registry.registerViewFactory("testType", viewFactory);

    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    controller.attach(ApplicationProvider.getApplicationContext(), mock(DartExecutor.class));
    controller.attachToView(flutterView);
    controller.createFlutterPlatformView(
        PlatformViewCreationRequest.createHCPPRequest(
            0, "testType", View.LAYOUT_DIRECTION_LTR, null));

    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame(/* waitForDirectCommit= */ true);
    controller.onDisplayPlatformView(0, 10, 20, 100, 200, 100, 200, new FlutterMutatorsStack());
    controller.swapTransactions();
    controller.onEndFrame();

    // Neither View hierarchy mutations nor applyTransactionOnDraw may happen before prior direct
    // transactions have committed.
    assertNull(controller.getPlatformViewParent(0));
    verify(flutterView, never()).addView(any());
    verify(rootSurfaceControl, never()).applyTransactionOnDraw(any());
    verify(mockJNI, never()).onEndFrameTransactionCommitted(anyInt());

    // Direct transactions finish committing -> deferred View ops + raster tx apply together.
    controller.onDirectTransactionsCommitted();

    FlutterMutatorView parent = controller.getPlatformViewParent(0);
    assertNotNull(parent);
    assertEquals(View.VISIBLE, parent.getVisibility());
    ArgumentCaptor<SurfaceControl.Transaction> appliedCaptor =
        ArgumentCaptor.forClass(SurfaceControl.Transaction.class);
    verify(rootSurfaceControl, times(1)).applyTransactionOnDraw(appliedCaptor.capture());
    verify(mockJNI, never()).onEndFrameTransactionCommitted(anyInt());

    // Firing ViewRootImpl's TransactionCommittedListener reports count 1 back to native.
    ShadowTransactionCommittedListeners shadowTx = Shadow.extract(appliedCaptor.getValue());
    shadowTx.fireAll();
    shadowMainLooper().idle();
    verify(mockJNI, times(1)).onEndFrameTransactionCommitted(1);
  }

  @Test
  @Config(
      shadows = {
        ShadowPlatformTaskQueue.class,
        ShadowRecordingTransaction.class,
      })
  public void directToPlatformDeferral_mergesDeferredRasterTransactionOnDirectCommit() {
    ShadowRecordingTransaction.reset();
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    controller.setFlutterJNI(mock(FlutterJNI.class));

    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    controller.attachToView(flutterView);

    SurfaceControl.Transaction rasterTx = createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame(/* waitForDirectCommit= */ true);
    controller.swapTransactions();
    controller.onEndFrame();

    assertTrue(ShadowRecordingTransaction.merged.isEmpty());
    verify(rootSurfaceControl, never()).applyTransactionOnDraw(any());

    controller.onDirectTransactionsCommitted();

    verify(rootSurfaceControl, times(1)).applyTransactionOnDraw(any());
    assertTrue(ShadowRecordingTransaction.merged.contains(rasterTx));
  }

  @Test
  @Config(shadows = {ShadowPlatformTaskQueue.class, ShadowTransactionCommittedListeners.class})
  public void directToPlatformDeferral_coalescesMultipleFramesWhileWaitingForDirectCommit() {
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    controller.attachToView(flutterView);

    // Two platform frames arrive while direct transactions are still uncommitted.
    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame(/* waitForDirectCommit= */ true);
    controller.swapTransactions();
    controller.onEndFrame();

    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame(/* waitForDirectCommit= */ true);
    controller.swapTransactions();
    controller.onEndFrame();

    verify(rootSurfaceControl, never()).applyTransactionOnDraw(any());

    // Both coalesced frames commit in a single transaction reporting frameCount == 2.
    controller.onDirectTransactionsCommitted();
    ArgumentCaptor<SurfaceControl.Transaction> appliedCaptor =
        ArgumentCaptor.forClass(SurfaceControl.Transaction.class);
    verify(rootSurfaceControl, times(1)).applyTransactionOnDraw(appliedCaptor.capture());

    ShadowTransactionCommittedListeners shadowTx = Shadow.extract(appliedCaptor.getValue());
    shadowTx.fireAll();
    shadowMainLooper().idle();
    verify(mockJNI, times(1)).onEndFrameTransactionCommitted(2);
  }

  @Test
  @Config(shadows = {ShadowPlatformTaskQueue.class, ShadowTransactionCommittedListeners.class})
  public void directToPlatformDeferral_detachFromViewDropsQueuedFramesAndClearsWait() {
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    controller.attachToView(flutterView);

    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame(/* waitForDirectCommit= */ true);
    controller.swapTransactions();
    controller.onEndFrame();

    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame(/* waitForDirectCommit= */ true);
    controller.swapTransactions();
    controller.onEndFrame();

    controller.detachFromView();

    // Detach drops both queued frames and reports count 2 immediately.
    verify(mockJNI, times(1)).onEndFrameTransactionCommitted(2);

    // A stale onDirectTransactionsCommitted() arriving after detach is a clean no-op.
    controller.onDirectTransactionsCommitted();
    verify(rootSurfaceControl, never()).applyTransactionOnDraw(any());

    // Re-attaching starts fresh with waitingForDirectCommit cleared.
    controller.attachToView(flutterView);
    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame(/* waitForDirectCommit= */ false);
    controller.swapTransactions();
    controller.onEndFrame();
    verify(rootSurfaceControl, times(1)).applyTransactionOnDraw(any());
  }

  @Test
  @Config(shadows = {ShadowPlatformTaskQueue.class, ShadowTransactionCommittedListeners.class})
  public void directToPlatformDeferral_onBeginFrameFalseFlushesPendingDirectWait() {
    PlatformViewsController2 controller =
        new PlatformViewsController2() {
          @Override
          boolean shouldDeferUntilNextTraversal() {
            return true;
          }
        };
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    controller.attachToView(flutterView);

    // Frame 1 defers waiting on direct commit.
    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame(/* waitForDirectCommit= */ true);
    controller.swapTransactions();
    controller.onEndFrame();
    verify(rootSurfaceControl, never()).applyTransactionOnDraw(any());

    // Frame 2 arrives after direct frames drained (before the posted wakeup task ran).
    // onBeginFrame(false) must flush Frame 1 immediately and stage it for traversal, so Frame 2
    // then defers behind Frame 1's traversal.
    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame(/* waitForDirectCommit= */ false);
    verify(rootSurfaceControl, times(1)).applyTransactionOnDraw(any());
    controller.swapTransactions();
    controller.onEndFrame();
    // Frame 2 is queued behind Frame 1's traversal.
    verify(rootSurfaceControl, times(1)).applyTransactionOnDraw(any());

    // Late wakeup task is a harmless no-op; completing the traversal commits Frame 2.
    controller.onDirectTransactionsCommitted();
    verify(rootSurfaceControl, times(1)).applyTransactionOnDraw(any());
    shadowMainLooper().idle();
    verify(rootSurfaceControl, times(2)).applyTransactionOnDraw(any());
  }

  @Test
  @Config(shadows = {ShadowPlatformTaskQueue.class, ShadowTransactionCommittedListeners.class})
  public void
      directToPlatformDeferral_simultaneousTraversalAndDirectWaitRequiresBothBeforeReplay() {
    // Subcase 1: Traversal completes before direct transactions commit.
    PlatformViewsController2 controller1 =
        new PlatformViewsController2() {
          @Override
          boolean shouldDeferUntilNextTraversal() {
            return true;
          }
        };
    controller1.setRegistry(new PlatformViewRegistryImpl());
    controller1.setFlutterJNI(mock(FlutterJNI.class));
    FlutterView flutterView1 = mock(FlutterView.class);
    AttachedSurfaceControl root1 = mock(AttachedSurfaceControl.class);
    when(flutterView1.getRootSurfaceControl()).thenReturn(root1);
    controller1.attachToView(flutterView1);

    // Frame 1 stages for traversal (frameStagedForTraversal == true).
    createAndPublishRasterTransaction(controller1);
    controller1.sealFrameTransactions();
    controller1.onBeginFrame(/* waitForDirectCommit= */ false);
    controller1.swapTransactions();
    controller1.onEndFrame();
    verify(root1, times(1)).applyTransactionOnDraw(any());

    // Frame 2 arrives with waitForDirectCommit == true while Frame 1 is staged for traversal.
    createAndPublishRasterTransaction(controller1);
    controller1.sealFrameTransactions();
    controller1.onBeginFrame(/* waitForDirectCommit= */ true);
    controller1.swapTransactions();
    controller1.onEndFrame();

    // Completing traversal alone must NOT replay Frame 2 while waitingForDirectCommit is true.
    shadowMainLooper().idle();
    verify(root1, times(1)).applyTransactionOnDraw(any());

    // Once direct commit arrives, Frame 2 replays.
    controller1.onDirectTransactionsCommitted();
    verify(root1, times(2)).applyTransactionOnDraw(any());

    // Subcase 2: Direct transactions commit before traversal completes.
    PlatformViewsController2 controller2 =
        new PlatformViewsController2() {
          @Override
          boolean shouldDeferUntilNextTraversal() {
            return true;
          }
        };
    controller2.setRegistry(new PlatformViewRegistryImpl());
    controller2.setFlutterJNI(mock(FlutterJNI.class));
    FlutterView flutterView2 = mock(FlutterView.class);
    AttachedSurfaceControl root2 = mock(AttachedSurfaceControl.class);
    when(flutterView2.getRootSurfaceControl()).thenReturn(root2);
    controller2.attachToView(flutterView2);

    createAndPublishRasterTransaction(controller2);
    controller2.sealFrameTransactions();
    controller2.onBeginFrame(/* waitForDirectCommit= */ false);
    controller2.swapTransactions();
    controller2.onEndFrame();
    verify(root2, times(1)).applyTransactionOnDraw(any());

    createAndPublishRasterTransaction(controller2);
    controller2.sealFrameTransactions();
    controller2.onBeginFrame(/* waitForDirectCommit= */ true);
    controller2.swapTransactions();
    controller2.onEndFrame();

    // Direct commit alone must NOT replay Frame 2 while frameStagedForTraversal is true.
    controller2.onDirectTransactionsCommitted();
    verify(root2, times(1)).applyTransactionOnDraw(any());

    // Once traversal completes, Frame 2 replays.
    shadowMainLooper().idle();
    verify(root2, times(2)).applyTransactionOnDraw(any());
  }

  @Test
  @Config(shadows = {ShadowPlatformTaskQueue.class})
  public void directToPlatformDeferral_ignoredWhenNoRootSurfaceControl() {
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI mockJNI = mock(FlutterJNI.class);
    controller.setFlutterJNI(mockJNI);

    FlutterView flutterView = mock(FlutterView.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(null);
    controller.attachToView(flutterView);

    createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame(/* waitForDirectCommit= */ true);
    controller.swapTransactions();
    controller.onEndFrame();

    // Must not defer into queuedFrame when there is no root SurfaceControl; reports immediately.
    verify(mockJNI, times(1)).onEndFrameTransactionCommitted(1);

    // Late wakeup is a clean no-op.
    controller.onDirectTransactionsCommitted();
    verify(mockJNI, times(1)).onEndFrameTransactionCommitted(1);
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowRecordingSurfaceControlBuilder.class
      })
  public void createOverlaySurfaceOnBackgroundThreadDefersReparentToCommitActiveFrame()
      throws Exception {
    ShadowRecordingSurfaceControlBuilder.reset();
    TransactionTrackingController controller = new TransactionTrackingController();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI jni = new FlutterJNI();
    jni.setPlatformViewsController2(controller);

    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    SurfaceControl.Transaction reparentTx = spy(new SurfaceControl.Transaction());
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    when(rootSurfaceControl.buildReparentTransaction(any())).thenReturn(reparentTx);
    controller.attachToView(flutterView);

    AtomicReference<Throwable> threadError = new AtomicReference<>();
    Thread rasterThread =
        new Thread(
            () -> {
              try {
                assertNotNull(jni.createOverlaySurface2(1080, 2400));
              } catch (Throwable t) {
                threadError.set(t);
              }
            },
            "fake-raster");
    rasterThread.start();
    rasterThread.join(10000);
    assertFalse(rasterThread.isAlive());
    if (threadError.get() != null) {
      throw new AssertionError("createOverlaySurface2 failed on raster thread", threadError.get());
    }

    // Creating the overlay surface on the raster thread must use the passed dimensions directly
    // without touching FlutterView layout/rootSurfaceControl or applying a reparent transaction.
    assertEquals(1, ShadowRecordingSurfaceControlBuilder.bufferSizes.size());
    assertArrayEquals(
        new int[] {1080, 2400}, ShadowRecordingSurfaceControlBuilder.bufferSizes.get(0));
    verify(flutterView, never()).getWidth();
    verify(flutterView, never()).getHeight();
    verify(flutterView, never()).getRootSurfaceControl();
    verify(rootSurfaceControl, never()).buildReparentTransaction(any());
    verify(reparentTx, never()).apply();

    // showOverlaySurface() only records visibility; reparenting happens once during commit.
    controller.onBeginFrame();
    controller.showOverlaySurface();
    verify(rootSurfaceControl, never()).buildReparentTransaction(any());

    controller.swapTransactions();
    controller.onEndFrame();
    verify(rootSurfaceControl, times(1)).buildReparentTransaction(any(SurfaceControl.class));
    verify(reparentTx).setLayer(any(SurfaceControl.class), eq(1000));
    verify(reparentTx).close();
    verify(reparentTx, never()).apply();
    verify(rootSurfaceControl, times(1))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));

    // Subsequent show/hide commits for the same overlay do not reparent again.
    controller.onBeginFrame();
    controller.hideOverlaySurface();
    controller.showOverlaySurface();
    controller.swapTransactions();
    controller.onEndFrame();
    verify(rootSurfaceControl, times(1)).buildReparentTransaction(any(SurfaceControl.class));
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowRecordingSurfaceControlBuilder.class,
        ShadowRecordingTransaction.class
      })
  public void createOverlaySurfaceUsesPassedDimensionsAndClampsNonPositive() {
    ShadowRecordingSurfaceControlBuilder.reset();
    ShadowRecordingTransaction.reset();
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());

    // Even when flutterView is null, the requested dimensions must be passed to setBufferSize.
    assertNotNull(controller.createOverlaySurface(1080, 2400));
    assertEquals(1, ShadowRecordingSurfaceControlBuilder.bufferSizes.size());
    assertArrayEquals(
        new int[] {1080, 2400}, ShadowRecordingSurfaceControlBuilder.bufferSizes.get(0));

    // Destroying the overlay unparents the SurfaceControl and clears state.
    controller.destroyOverlaySurface();
    assertEquals(1, ShadowRecordingTransaction.unparented.size());

    // Non-positive dimensions are clamped to 1x1 so SurfaceControl.Builder does not throw.
    assertNotNull(controller.createOverlaySurface(0, -5));
    assertEquals(2, ShadowRecordingSurfaceControlBuilder.bufferSizes.size());
    assertArrayEquals(new int[] {1, 1}, ShadowRecordingSurfaceControlBuilder.bufferSizes.get(1));
    controller.destroyOverlaySurface();
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowRecordingTransaction.class
      })
  public void
      createOverlaySurfaceWhenRootSurfaceControlUnavailableReparentsWhenAttachedOnLaterFrame() {
    ShadowRecordingTransaction.reset();
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());

    // Create the overlay surface before a FlutterView is attached (or while detached).
    assertNotNull(controller.createOverlaySurface(1080, 2400));

    // Attach a FlutterView whose window is not yet attached (getRootSurfaceControl() == null).
    FlutterView flutterView = mock(FlutterView.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(null);
    controller.attachToView(flutterView);

    // Frame 1 calls showOverlaySurface(), swapTransactions(), and onEndFrame() while
    // getRootSurfaceControl() is still null.
    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.swapTransactions();
    controller.onEndFrame();

    // On Frame 2, the window is attached so getRootSurfaceControl() is available. Even without a
    // second showOverlaySurface() call (since C++ only calls showOverlaySurface2() on the hidden ->
    // shown transition), commitActiveFrame() must reparent and re-sync visibility.
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    SurfaceControl.Transaction reparentTx = spy(new SurfaceControl.Transaction());
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    when(rootSurfaceControl.buildReparentTransaction(any())).thenReturn(reparentTx);

    ShadowRecordingTransaction.reset();
    SurfaceControl.Transaction rasterTx = createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.swapTransactions();
    controller.onEndFrame();

    verify(rootSurfaceControl, times(1)).buildReparentTransaction(any(SurfaceControl.class));
    verify(reparentTx).setLayer(any(SurfaceControl.class), eq(1000));
    verify(reparentTx).close();
    verify(rootSurfaceControl, times(1))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    assertTrue(ShadowRecordingTransaction.merged.contains(reparentTx));
    assertTrue(ShadowRecordingTransaction.merged.contains(rasterTx));
    assertEquals(Arrays.asList(Boolean.TRUE), ShadowRecordingTransaction.visibilityChanges);
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowRecordingTransaction.class
      })
  public void showOverlaySurfaceWhileFrameStagedForTraversalDefersReparentToQueuedFrame() {
    ShadowRecordingTransaction.reset();
    PlatformViewsController2 controller =
        new PlatformViewsController2() {
          @Override
          boolean shouldDeferUntilNextTraversal() {
            return true;
          }
        };
    controller.setRegistry(new PlatformViewRegistryImpl());

    FlutterJNI jni = new FlutterJNI();
    jni.attachToNative();
    FlutterView flutterView = spy(attach(jni, controller));
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    SurfaceControl.Transaction reparentTx = spy(new SurfaceControl.Transaction());
    doReturn(rootSurfaceControl).when(flutterView).getRootSurfaceControl();
    when(rootSurfaceControl.buildReparentTransaction(any())).thenReturn(reparentTx);
    controller.attachToView(flutterView);

    // Frame 1 (without overlay) commits and stages traversal deferral.
    SurfaceControl.Transaction rasterTx1 = createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.swapTransactions();
    controller.onEndFrame();
    verify(rootSurfaceControl, times(1))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));

    // Frame 2 creates the overlay and calls showOverlaySurface() while Frame 1 is still staged for
    // traversal. Reparenting must be deferred until Frame 1's traversal completes.
    ShadowRecordingTransaction.reset();
    controller.createOverlaySurface(1080, 2400);
    SurfaceControl.Transaction rasterTx2 = createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.swapTransactions();
    controller.onEndFrame();

    verify(rootSurfaceControl, never()).buildReparentTransaction(any());
    verify(rootSurfaceControl, times(1))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));

    ShadowLooper.idleMainLooper();

    verify(rootSurfaceControl, times(1)).buildReparentTransaction(any(SurfaceControl.class));
    verify(reparentTx).setLayer(any(SurfaceControl.class), eq(1000));
    verify(rootSurfaceControl, times(2))
        .applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    assertTrue(ShadowRecordingTransaction.merged.contains(reparentTx));
    assertTrue(ShadowRecordingTransaction.merged.contains(rasterTx2));
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowRecordingTransaction.class
      })
  public void buildReparentTransactionReturningNullRetriesOnSubsequentFrame() {
    ShadowRecordingTransaction.reset();
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());

    assertNotNull(controller.createOverlaySurface(1080, 2400));

    // ViewRootImpl can be non-null while its underlying SurfaceControl is not yet valid, causing
    // buildReparentTransaction() to return null on Frame 1.
    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    when(rootSurfaceControl.buildReparentTransaction(any())).thenReturn(null);
    controller.attachToView(flutterView);

    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.swapTransactions();
    controller.onEndFrame();
    verify(rootSurfaceControl, times(1)).buildReparentTransaction(any(SurfaceControl.class));

    // On Frame 2, ViewRootImpl's SurfaceControl is ready so buildReparentTransaction() succeeds.
    // Even without another showOverlaySurface() call, commitActiveFrame() must retry reparenting.
    SurfaceControl.Transaction reparentTx = spy(new SurfaceControl.Transaction());
    when(rootSurfaceControl.buildReparentTransaction(any())).thenReturn(reparentTx);

    ShadowRecordingTransaction.reset();
    SurfaceControl.Transaction rasterTx = createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.swapTransactions();
    controller.onEndFrame();

    verify(rootSurfaceControl, times(2)).buildReparentTransaction(any(SurfaceControl.class));
    verify(reparentTx).setLayer(any(SurfaceControl.class), eq(1000));
    verify(reparentTx).close();
    assertTrue(ShadowRecordingTransaction.merged.contains(reparentTx));
    assertTrue(ShadowRecordingTransaction.merged.contains(rasterTx));
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowRecordingTransaction.class
      })
  public void detachRecreateAndAttachToNewFlutterViewSchedulesFrameAndReparents() {
    ShadowRecordingTransaction.reset();
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI mockJni = mock(FlutterJNI.class);
    when(mockJni.isAttached()).thenReturn(true);
    controller.setFlutterJNI(mockJni);

    FlutterView firstView = mock(FlutterView.class);
    AttachedSurfaceControl firstRoot = mock(AttachedSurfaceControl.class);
    SurfaceControl.Transaction firstReparentTx = spy(new SurfaceControl.Transaction());
    when(firstView.getRootSurfaceControl()).thenReturn(firstRoot);
    when(firstRoot.buildReparentTransaction(any())).thenReturn(firstReparentTx);
    controller.attachToView(firstView);
    verify(mockJni, never()).scheduleFrame();

    assertNotNull(controller.createOverlaySurface(1080, 2400));
    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.swapTransactions();
    controller.onEndFrame();
    verify(firstRoot, times(1)).buildReparentTransaction(any(SurfaceControl.class));
    verify(firstReparentTx).setLayer(any(SurfaceControl.class), eq(1000));

    // Realistic view-swap lifecycle: detachFromView() destroys the previous overlay and clears
    // flutterView, then the raster thread recreates the overlay while flutterView == null before
    // attachToView(secondView) runs.
    controller.detachFromView();
    assertNotNull(controller.createOverlaySurface(1080, 2400));

    FlutterView secondView = mock(FlutterView.class);
    AttachedSurfaceControl secondRoot = mock(AttachedSurfaceControl.class);
    SurfaceControl.Transaction secondReparentTx = spy(new SurfaceControl.Transaction());
    when(secondView.getRootSurfaceControl()).thenReturn(secondRoot);
    when(secondRoot.buildReparentTransaction(any())).thenReturn(secondReparentTx);
    controller.attachToView(secondView);
    // Attaching with a pending overlay reparent schedules a retry frame so static UIs recover.
    verify(mockJni, times(1)).scheduleFrame();

    // Next frame commits without another showOverlaySurface() call and must reparent the overlay
    // to secondView's rootSurfaceControl.
    ShadowRecordingTransaction.reset();
    SurfaceControl.Transaction rasterTx = createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.swapTransactions();
    controller.onEndFrame();

    verify(secondRoot, times(1)).buildReparentTransaction(any(SurfaceControl.class));
    verify(secondReparentTx).setLayer(any(SurfaceControl.class), eq(1000));
    verify(secondReparentTx).close();
    verify(secondRoot, times(1)).applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    assertTrue(ShadowRecordingTransaction.merged.contains(secondReparentTx));
    assertTrue(ShadowRecordingTransaction.merged.contains(rasterTx));
    controller.destroyOverlaySurface();
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowRecordingTransaction.class
      })
  public void attachToNewFlutterViewWhileOverlayAlreadyParentedReparentsOnNextFrame() {
    ShadowRecordingTransaction.reset();
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterJNI mockJni = mock(FlutterJNI.class);
    when(mockJni.isAttached()).thenReturn(true);
    controller.setFlutterJNI(mockJni);

    FlutterView firstView = mock(FlutterView.class);
    AttachedSurfaceControl firstRoot = mock(AttachedSurfaceControl.class);
    SurfaceControl.Transaction firstReparentTx = spy(new SurfaceControl.Transaction());
    when(firstView.getRootSurfaceControl()).thenReturn(firstRoot);
    when(firstRoot.buildReparentTransaction(any())).thenReturn(firstReparentTx);
    controller.attachToView(firstView);

    // Frame 1 creates, shows, and commits the overlay so overlaySurfaceNeedsReparent is now false.
    assertNotNull(controller.createOverlaySurface(1080, 2400));
    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.swapTransactions();
    controller.onEndFrame();
    verify(firstRoot, times(1)).buildReparentTransaction(any(SurfaceControl.class));

    // Re-attaching directly to a new FlutterView while the overlay is already parented must re-arm
    // reparenting and schedule a retry frame only when FlutterJNI is attached.
    FlutterView detachedJniView = mock(FlutterView.class);
    when(mockJni.isAttached()).thenReturn(false);
    controller.attachToView(detachedJniView);
    verify(mockJni, never()).scheduleFrame();

    FlutterView secondView = mock(FlutterView.class);
    AttachedSurfaceControl secondRoot = mock(AttachedSurfaceControl.class);
    SurfaceControl.Transaction secondReparentTx = spy(new SurfaceControl.Transaction());
    when(secondView.getRootSurfaceControl()).thenReturn(secondRoot);
    when(secondRoot.buildReparentTransaction(any())).thenReturn(secondReparentTx);
    when(mockJni.isAttached()).thenReturn(true);
    controller.attachToView(secondView);
    verify(mockJni, times(1)).scheduleFrame();

    // Next frame commits without another showOverlaySurface() call and must reparent the existing
    // overlay to secondView's rootSurfaceControl.
    ShadowRecordingTransaction.reset();
    SurfaceControl.Transaction rasterTx = createAndPublishRasterTransaction(controller);
    controller.sealFrameTransactions();
    controller.onBeginFrame();
    controller.swapTransactions();
    controller.onEndFrame();

    verify(secondRoot, times(1)).buildReparentTransaction(any(SurfaceControl.class));
    verify(secondReparentTx).setLayer(any(SurfaceControl.class), eq(1000));
    verify(secondReparentTx).close();
    verify(secondRoot, times(1)).applyTransactionOnDraw(any(SurfaceControl.Transaction.class));
    assertTrue(ShadowRecordingTransaction.merged.contains(secondReparentTx));
    assertTrue(ShadowRecordingTransaction.merged.contains(rasterTx));
    controller.destroyOverlaySurface();
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowRecordingTransaction.class
      })
  public void destroyOverlaySurfaceEnqueuesDrawUnparentAfterPendingReparentAndReleases() {
    ShadowRecordingTransaction.reset();
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());

    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    SurfaceControl.Transaction reparentTx = spy(new SurfaceControl.Transaction());
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    when(rootSurfaceControl.buildReparentTransaction(any())).thenReturn(reparentTx);
    when(rootSurfaceControl.applyTransactionOnDraw(any())).thenReturn(true);
    controller.attachToView(flutterView);

    FlutterOverlaySurface overlay = controller.createOverlaySurface(1080, 2400);
    assertNotNull(overlay);
    assertTrue(overlay.getSurface().isValid());

    // Commit Frame 1: enqueues reparentTx via rootSurfaceControl.applyTransactionOnDraw(commitTx).
    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.swapTransactions();
    controller.onEndFrame();
    assertTrue(ShadowRecordingTransaction.merged.contains(reparentTx));

    // Destroy before ViewRootImpl draws Frame 1: must enqueue an unparent transaction via
    // applyTransactionOnDraw() strictly after the frame commit, invalidate to flush it, apply an
    // immediate fallback unparent, and release both Surface and SurfaceControl.
    controller.destroyOverlaySurface();

    ArgumentCaptor<SurfaceControl.Transaction> drawTxCaptor =
        ArgumentCaptor.forClass(SurfaceControl.Transaction.class);
    InOrder order = inOrder(flutterView, rootSurfaceControl);
    order.verify(flutterView).invalidate();
    order.verify(rootSurfaceControl).applyTransactionOnDraw(drawTxCaptor.capture());
    order.verify(rootSurfaceControl).applyTransactionOnDraw(drawTxCaptor.capture());
    order.verify(flutterView).invalidate();

    SurfaceControl.Transaction drawUnparentTx = drawTxCaptor.getAllValues().get(1);
    assertTrue(ShadowRecordingTransaction.unparentTransactions.contains(drawUnparentTx));
    assertEquals(1, ShadowRecordingTransaction.applied.size());
    assertTrue(
        ShadowRecordingTransaction.unparentTransactions.contains(
            ShadowRecordingTransaction.applied.get(0)));
    assertFalse(overlay.getSurface().isValid());
    assertFalse(ShadowRecordingTransaction.unparented.isEmpty());
    assertFalse(ShadowRecordingTransaction.unparented.get(0).isValid());
  }

  @Test
  @Config(
      shadows = {
        ShadowFlutterJNI.class,
        ShadowPlatformTaskQueue.class,
        ShadowRecordingTransaction.class
      })
  public void swapTransactionsDiscardReSyncsOverlayVisibilityWithoutSpuriousReparent() {
    ShadowRecordingTransaction.reset();
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());

    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    when(rootSurfaceControl.buildReparentTransaction(any()))
        .thenAnswer(invocation -> spy(new SurfaceControl.Transaction()));
    controller.attachToView(flutterView);

    // Frame 1 creates, shows, and commits the overlay so it is already parented.
    assertNotNull(controller.createOverlaySurface(1080, 2400));
    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.swapTransactions();
    controller.onEndFrame();
    verify(rootSurfaceControl, times(1)).buildReparentTransaction(any(SurfaceControl.class));

    // Frame 2 hides the overlay, swaps into activePlatformTransaction, then a second
    // swapTransactions() discards it before onEndFrame() runs.
    ShadowRecordingTransaction.reset();
    controller.onBeginFrame();
    controller.hideOverlaySurface();
    controller.swapTransactions();
    controller.swapTransactions();

    // Frame 3 commits with no new hideOverlaySurface() call: visibility (false) must be re-synced
    // without triggering a redundant buildReparentTransaction().
    ShadowRecordingTransaction.reset();
    controller.onEndFrame();
    verify(rootSurfaceControl, times(1)).buildReparentTransaction(any(SurfaceControl.class));
    assertEquals(Arrays.asList(Boolean.FALSE), ShadowRecordingTransaction.visibilityChanges);

    // Now test the un-reparented show discard path: recreate overlay, discard show's transaction,
    // and confirm the next commit both reparents once and re-syncs visibility (true).
    controller.destroyOverlaySurface();
    assertNotNull(controller.createOverlaySurface(1080, 2400));
    controller.onBeginFrame();
    controller.showOverlaySurface();
    controller.swapTransactions();
    controller.swapTransactions();

    ShadowRecordingTransaction.reset();
    controller.onEndFrame();
    verify(rootSurfaceControl, times(2)).buildReparentTransaction(any(SurfaceControl.class));
    assertEquals(Arrays.asList(Boolean.TRUE), ShadowRecordingTransaction.visibilityChanges);
  }

  @Test
  @Config(shadows = {ShadowFlutterJNI.class, ShadowPlatformTaskQueue.class})
  public void createOverlaySurfaceAndDestroyOverlaySurfaceConcurrentlyAreThreadSafe()
      throws Exception {
    PlatformViewsController2 controller = new PlatformViewsController2();
    controller.setRegistry(new PlatformViewRegistryImpl());
    FlutterView flutterView = mock(FlutterView.class);
    AttachedSurfaceControl rootSurfaceControl = mock(AttachedSurfaceControl.class);
    when(flutterView.getRootSurfaceControl()).thenReturn(rootSurfaceControl);
    when(rootSurfaceControl.buildReparentTransaction(any()))
        .thenAnswer(invocation -> new SurfaceControl.Transaction());
    controller.attachToView(flutterView);

    final int iterations = 100;
    final CyclicBarrier startBarrier = new CyclicBarrier(2);
    final AtomicReference<Throwable> threadError = new AtomicReference<>();
    Thread rasterThread =
        new Thread(
            () -> {
              try {
                startBarrier.await(10, TimeUnit.SECONDS);
                for (int i = 0; i < iterations; i++) {
                  assertNotNull(controller.createOverlaySurface(1080, 2400));
                }
              } catch (Throwable t) {
                threadError.set(t);
              }
            },
            "fake-raster-concurrent");
    rasterThread.start();
    try {
      startBarrier.await(10, TimeUnit.SECONDS);
      for (int i = 0; i < iterations; i++) {
        controller.onBeginFrame();
        controller.showOverlaySurface();
        controller.swapTransactions();
        controller.onEndFrame();
        controller.onBeginFrame();
        controller.hideOverlaySurface();
        controller.swapTransactions();
        controller.destroyOverlaySurface();
      }
    } finally {
      rasterThread.join(10000);
    }
    assertFalse("Concurrent raster thread did not finish", rasterThread.isAlive());
    if (threadError.get() != null) {
      throw new AssertionError("Concurrent overlay creation failed", threadError.get());
    }
    controller.destroyOverlaySurface();
  }

  private static ByteBuffer encodeMethodCall(MethodCall call) {
    final ByteBuffer buffer = StandardMethodCodec.INSTANCE.encodeMethodCall(call);
    buffer.rewind();
    return buffer;
  }

  private static void createPlatformView(
      FlutterJNI jni,
      PlatformViewsController2 PlatformViewsController2,
      int platformViewId,
      String viewType) {
    final Map<String, Object> args = new HashMap<>();
    args.put("id", platformViewId);
    args.put("viewType", viewType);
    args.put("direction", 0);
    args.put("width", 1.0);
    args.put("height", 1.0);

    final MethodCall platformCreateMethodCall = new MethodCall("create", args);

    jni.handlePlatformMessage(
        "flutter/platform_views_2",
        encodeMethodCall(platformCreateMethodCall),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
  }

  private static void setLayoutDirection(
      FlutterJNI jni,
      PlatformViewsController2 PlatformViewsController2,
      int platformViewId,
      int direction) {
    final Map<String, Object> args = new HashMap<>();
    args.put("id", platformViewId);
    args.put("direction", direction);

    final MethodCall platformSetDirectionMethodCall = new MethodCall("setDirection", args);

    jni.handlePlatformMessage(
        "flutter/platform_views_2",
        encodeMethodCall(platformSetDirectionMethodCall),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
  }

  private static void disposePlatformView(
      FlutterJNI jni, PlatformViewsController2 PlatformViewsController2, int platformViewId) {

    final Map<String, Object> args = new HashMap<>();
    args.put("id", platformViewId);

    final MethodCall platformDisposeMethodCall = new MethodCall("dispose", args);

    jni.handlePlatformMessage(
        "flutter/platform_views_2",
        encodeMethodCall(platformDisposeMethodCall),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
  }

  private static void rejectGesturePlatformView(
      FlutterJNI jni,
      PlatformViewsController2 platformViewsController,
      int platformViewId,
      long gestureId) {
    final Map<String, Object> args = new HashMap<>();
    args.put("id", platformViewId);
    args.put("gestureId", gestureId);

    final MethodCall platformRejectGestureMethodCall = new MethodCall("rejectGesture", args);

    jni.handlePlatformMessage(
        "flutter/platform_views_2",
        encodeMethodCall(platformRejectGestureMethodCall),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
  }

  private static void synchronizeToNativeViewHierarchy(
      FlutterJNI jni, PlatformViewsController2 PlatformViewsController2, boolean yes) {

    final MethodCall convertMethodCall = new MethodCall("synchronizeToNativeViewHierarchy", yes);

    jni.handlePlatformMessage(
        "flutter/platform_views_2",
        encodeMethodCall(convertMethodCall),
        /*replyId=*/ 0,
        /*messageData=*/ 0);
  }

  private static FlutterView attach(
      FlutterJNI jni, PlatformViewsController2 PlatformViewsController2) {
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
    attachToFlutterView(jni, PlatformViewsController2, flutterView);
    return flutterView;
  }

  private static void attachToFlutterView(
      FlutterJNI jni, PlatformViewsController2 PlatformViewsController2, FlutterView flutterView) {
    final DartExecutor executor = new DartExecutor(jni, mock(AssetManager.class));
    executor.onAttachedToJNI();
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
                    return 0;
                  }

                  @Override
                  public int getHeight() {
                    return 0;
                  }

                  @Override
                  public void setSize(int width, int height) {}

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

    final Context context = ApplicationProvider.getApplicationContext();

    PlatformViewsController oldController = new PlatformViewsController();

    PlatformViewsControllerDelegator platformViewsControllerDelegator =
        new PlatformViewsControllerDelegator(oldController, PlatformViewsController2);

    final FlutterEngine engine = mock(FlutterEngine.class);
    when(engine.getRenderer()).thenReturn(new FlutterRenderer(jni));
    when(engine.getMouseCursorChannel()).thenReturn(mock(MouseCursorChannel.class));
    when(engine.getTextInputChannel()).thenReturn(mock(TextInputChannel.class));
    when(engine.getSettingsChannel()).thenReturn(new SettingsChannel(executor));
    when(engine.getScribeChannel()).thenReturn(mock(ScribeChannel.class));
    when(engine.getPlatformViewsController2()).thenReturn(PlatformViewsController2);
    when(engine.getPlatformViewsController()).thenReturn(oldController);
    when(engine.getPlatformViewsControllerDelegator()).thenReturn(platformViewsControllerDelegator);
    when(engine.getLocalizationPlugin()).thenReturn(mock(LocalizationPlugin.class));
    when(engine.getAccessibilityChannel()).thenReturn(mock(AccessibilityChannel.class));
    when(engine.getDartExecutor()).thenReturn(executor);

    flutterView.attachToFlutterEngine(engine);
    PlatformViewsController2.attachToView(flutterView);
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

    public ShadowFlutterJNI() {}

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
   * Mirrors the native raster-thread flow: create an unpublished transaction, then publish it once
   * native writes are done. Tests that do not model in-flight writes publish immediately.
   */
  private static SurfaceControl.Transaction createAndPublishRasterTransaction(
      PlatformViewsController2 controller) {
    final SurfaceControl.Transaction tx = controller.createUnpublishedTransaction();
    controller.publishTransaction(tx);
    return tx;
  }

  /** Records transactions merged, visibility changes, unparenting, and immediate applies. */
  @Implements(SurfaceControl.Transaction.class)
  public static class ShadowRecordingTransaction {
    static final List<SurfaceControl.Transaction> merged = new ArrayList<>();
    static final List<Boolean> visibilityChanges = new ArrayList<>();
    static final List<SurfaceControl> unparented = new ArrayList<>();
    static final List<SurfaceControl.Transaction> unparentTransactions = new ArrayList<>();
    static final List<SurfaceControl.Transaction> applied = new ArrayList<>();

    @RealObject private SurfaceControl.Transaction realObject;

    static void reset() {
      merged.clear();
      visibilityChanges.clear();
      unparented.clear();
      unparentTransactions.clear();
      applied.clear();
    }

    @Implementation
    protected SurfaceControl.Transaction merge(SurfaceControl.Transaction other) {
      merged.add(other);
      return realObject;
    }

    @Implementation
    protected SurfaceControl.Transaction setVisibility(SurfaceControl sc, boolean visible) {
      visibilityChanges.add(visible);
      return realObject;
    }

    @Implementation
    protected SurfaceControl.Transaction reparent(SurfaceControl sc, SurfaceControl newParent) {
      if (newParent == null) {
        unparented.add(sc);
        unparentTransactions.add(realObject);
      }
      return realObject;
    }

    @Implementation
    protected void apply() {
      applied.add(realObject);
    }
  }

  /** Records buffer sizes passed to {@link SurfaceControl.Builder#setBufferSize(int, int)}. */
  @Implements(SurfaceControl.Builder.class)
  public static class ShadowRecordingSurfaceControlBuilder {
    static final List<int[]> bufferSizes = new ArrayList<>();

    @RealObject private SurfaceControl.Builder realObject;

    static void reset() {
      bufferSizes.clear();
    }

    @Implementation
    protected SurfaceControl.Builder setBufferSize(int width, int height) {
      bufferSizes.add(new int[] {width, height});
      return realObject;
    }
  }

  /**
   * Records the committed listeners of a {@link SurfaceControl.Transaction} so a test can fire
   * them. The native registration is a no-op under Robolectric.
   */
  @Implements(SurfaceControl.Transaction.class)
  public static class ShadowTransactionCommittedListeners {
    @RealObject private SurfaceControl.Transaction realTransaction;
    final List<Runnable> listeners = new ArrayList<>();

    public ShadowTransactionCommittedListeners() {}

    @Implementation(minSdk = API_LEVELS.API_33)
    protected SurfaceControl.Transaction addTransactionCommittedListener(
        Executor executor, SurfaceControl.TransactionCommittedListener listener) {
      listeners.add(() -> executor.execute(listener::onTransactionCommitted));
      return realTransaction;
    }

    void fireAll() {
      for (Runnable listener : listeners) {
        listener.run();
      }
    }
  }
}
