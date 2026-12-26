// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.plugin.platform;

import static io.flutter.Build.API_LEVELS;

import android.content.Context;
import android.graphics.Path;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.RectF;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.Message;
import android.util.SparseArray;
import android.view.AttachedSurfaceControl;
import android.view.Choreographer;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.MotionEvent.PointerCoords;
import android.view.MotionEvent.PointerProperties;
import android.view.Surface;
import android.view.SurfaceControl;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.RequiresApi;
import androidx.annotation.UiThread;
import androidx.annotation.VisibleForTesting;
import io.flutter.BuildConfig;
import io.flutter.Log;
import io.flutter.embedding.android.AndroidTouchProcessor;
import io.flutter.embedding.android.FlutterView;
import io.flutter.embedding.android.MotionEventTracker;
import io.flutter.embedding.engine.FlutterJNI;
import io.flutter.embedding.engine.FlutterOverlaySurface;
import io.flutter.embedding.engine.dart.DartExecutor;
import io.flutter.embedding.engine.mutatorsstack.*;
import io.flutter.embedding.engine.renderer.FlutterRenderer;
import io.flutter.embedding.engine.systemchannels.PlatformViewCreationRequest;
import io.flutter.embedding.engine.systemchannels.PlatformViewTouch;
import io.flutter.embedding.engine.systemchannels.PlatformViewsChannel2;
import io.flutter.plugin.editing.TextInputPlugin;
import io.flutter.view.AccessibilityBridge;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.List;

/**
 * Manages platform views.
 *
 * <p>Each {@link io.flutter.embedding.engine.FlutterEngine} has a single platform views controller.
 * A platform views controller can be attached to at most one Flutter view.
 * [PlatformViewsController2] is intentionally a different class from [PlatformViewsController] in
 * order to separate out the complexity of the first 3 platform view implementations (Virtual
 * Display, Texture Layer, and Hybrid Composition). From the 4th platform view implementation,
 * Hybrid Composition++.
 */
public class PlatformViewsController2 implements PlatformViewsAccessibilityDelegate {
  private static final String TAG = "PlatformViewsController2";

  private PlatformViewRegistryImpl registry;
  private AndroidTouchProcessor androidTouchProcessor;
  private Context context;
  private FlutterView flutterView;
  private FlutterJNI flutterJNI = null;

  @Nullable private TextInputPlugin textInputPlugin;

  private PlatformViewsChannel2 platformViewsChannel;
  private final AccessibilityEventsDelegate accessibilityEventsDelegate;

  private final SparseArray<PlatformView> platformViews;
  private final SparseArray<FlutterMutatorView> platformViewParent;
  private final MotionEventTracker motionEventTracker;

  private static final class PublishedTransaction {
    final SurfaceControl.Transaction transaction;
    long cancelHandle;

    PublishedTransaction(@NonNull SurfaceControl.Transaction transaction, long cancelHandle) {
      this.transaction = transaction;
      this.cancelHandle = cancelHandle;
    }
  }

  private static final class PendingSurfaceClip {
    final SurfaceView surfaceView;
    SurfaceHolder.Callback callback;
    float opacity;
    final Rect crop;
    boolean removed = false;

    PendingSurfaceClip(@NonNull SurfaceView surfaceView, float opacity, @NonNull Rect crop) {
      this.surfaceView = surfaceView;
      this.opacity = opacity;
      this.crop = new Rect(crop);
    }

    void removeCallback() {
      if (!removed && callback != null) {
        removed = true;
        surfaceView.getHolder().removeCallback(callback);
      }
    }
  }

  private static final class PendingRasterFrame {
    final long frameId;
    final ArrayList<PublishedTransaction> transactions;

    PendingRasterFrame(long frameId, ArrayList<PublishedTransaction> transactions) {
      this.frameId = frameId;
      this.transactions = transactions;
    }
  }

  private static final long UNTRACKED_FRAME_ID = 0L;
  private static final long STALE_FRAME_ID = -1L;

  // Guarded by transactionLock: the raster thread appends to pendingRasterTransactions during a
  // frame and seals the frame's batch into pendingRasterFrames with a monotonic frameId; the
  // platform thread pairs onBeginFrame() / swapTransactions() with that frameId, and
  // dropTransactions() advances minValidRasterFrameId (and invalidates any in-progress unsealed
  // frame) so pre-detach tasks cannot mutate a newly attached view or steal its batch.
  private final ArrayList<PublishedTransaction> pendingRasterTransactions;
  private final ArrayDeque<PendingRasterFrame> pendingRasterFrames = new ArrayDeque<>();
  private long nextRasterFrameId = 1L;
  private long minValidRasterFrameId = 1L;
  private boolean detachedFromView = false;
  private boolean droppedFrameWhileDetached = false;
  private boolean pendingFrameStarted = false;
  private boolean pendingFrameInvalidated = false;
  private final Object transactionLock = new Object();

  // Platform-thread only: populated by swapTransactions(), drained by onEndFrame().
  private final ArrayList<PublishedTransaction> activeRasterTransactions;
  // Platform-thread only: frameId accepted by the most recent onBeginFrame().
  private long activeFrameId = UNTRACKED_FRAME_ID;

  // Platform-thread only. Clips and overlay visibility share one transaction per frame.
  private SurfaceControl.Transaction pendingPlatformTransaction;
  private SurfaceControl.Transaction activePlatformTransaction;

  // Platform-thread only. Set by onBeginFrame() and cleared by swapTransactions() (and
  // dropTransactions()): only mutations recorded through platformTransaction() or deferred into
  // pendingViewOps in between are applied by this frame's onEndFrame().
  private boolean frameInProgress = false;

  private static final class QueuedFrame {
    final ArrayList<Runnable> viewOps = new ArrayList<>();
    @Nullable Runnable resizeOp;
    @Nullable SurfaceControl.Transaction platformTransaction;
    final ArrayList<PublishedTransaction> rasterTransactions = new ArrayList<>();
    int frameCount = 0;
  }

  // Platform-thread only: defers frames that arrive either before the current Choreographer
  // traversal has drawn the already-staged frame (at most one frame consumed per VSync) or while
  // prior direct-routed swapchain transactions are still uncommitted in SurfaceFlinger.
  private final ArrayList<Runnable> pendingViewOps = new ArrayList<>();
  @Nullable private Runnable pendingResizeOp;
  @Nullable private QueuedFrame queuedFrame;
  private boolean frameStagedForTraversal = false;
  private boolean choreographerCallbackFired = false;
  private boolean waitingForDirectCommit = false;
  @Nullable private Handler mainHandler;
  private final Runnable traversalCompleteRunnable =
      () -> {
        if (Build.VERSION.SDK_INT >= API_LEVELS.API_34) {
          onTraversalComplete();
        }
      };
  private final Choreographer.FrameCallback traversalFrameCallback =
      frameTimeNanos -> {
        choreographerCallbackFired = true;
        final Handler handler = getMainHandler();
        Message msg = Message.obtain(handler, traversalCompleteRunnable);
        msg.setAsynchronous(true);
        handler.sendMessageAtFrontOfQueue(msg);
      };

  // Guarded by overlayLock: createOverlaySurface() may be called from the raster thread while
  // show/hide/destroyOverlaySurface(), commitActiveFrame(), and view attachment run on the UI
  // thread.
  // Lock order: SurfacePool::mutex_ -> overlayLock. Never call into the engine (FlutterJNI) or
  // block on the raster thread while holding overlayLock.
  private final Object overlayLock = new Object();
  @Nullable private Surface overlayerSurface = null;
  @Nullable private SurfaceControl overlaySurfaceControl = null;
  private boolean overlaySurfaceNeedsReparent = false;
  private boolean overlaySurfaceNeedsVisibilitySync = false;
  @Nullable private Boolean overlaySurfaceVisible = null;
  // Platform-thread only: tracks whether native has been notified of pending overlay work so
  // steady-state frames avoid redundant JNI calls.
  private boolean lastReportedPendingOverlaySync = false;

  private final SparseArray<PendingSurfaceClip> pendingSurfaceClips = new SparseArray<>();

  public PlatformViewsController2() {
    accessibilityEventsDelegate = new AccessibilityEventsDelegate();
    platformViews = new SparseArray<>();
    platformViewParent = new SparseArray<>();
    pendingRasterTransactions = new ArrayList<>();
    activeRasterTransactions = new ArrayList<>();
    motionEventTracker = MotionEventTracker.getInstance();
  }

  public void setRegistry(@NonNull PlatformViewRegistry registry) {
    this.registry = (PlatformViewRegistryImpl) registry;
  }

  /** Whether the SurfaceControl swapchain mode is enabled. */
  public void setFlutterJNI(FlutterJNI flutterJNI) {
    this.flutterJNI = flutterJNI;
    this.lastReportedPendingOverlaySync = false;
  }

  @Override
  public boolean usesVirtualDisplay(int id) {
    return false;
  }

  public PlatformView createFlutterPlatformView(@NonNull PlatformViewCreationRequest request) {
    final PlatformViewFactory viewFactory = registry.getFactory(request.viewType);
    if (viewFactory == null) {
      throw new IllegalStateException(
          "Trying to create a platform view of unregistered type: " + request.viewType);
    }

    Object createParams = null;
    if (request.params != null) {
      createParams = viewFactory.getCreateArgsCodec().decodeMessage(request.params);
    }
    final PlatformView platformView = viewFactory.create(context, request.viewId, createParams);

    // Configure the view to match the requested layout direction.
    final View embeddedView = platformView.getView();
    if (embeddedView == null) {
      throw new IllegalStateException(
          "PlatformView#getView() returned null, but an Android view reference was expected.");
    }
    embeddedView.setLayoutDirection(request.direction);
    platformViews.put(request.viewId, platformView);
    maybeInvokeOnFlutterViewAttached(platformView);
    return platformView;
  }

  /**
   * Translates an original touch event to have the same locations as the ones that Flutter
   * calculates (because original + flutter's - original = flutter's).
   *
   * @param originalEvent The saved original input event.
   * @param pointerCoords The coordinates that Flutter thinks the touch is happening at.
   */
  private static void translateMotionEvent(
      MotionEvent originalEvent, PointerCoords[] pointerCoords) {
    if (pointerCoords.length < 1) {
      return;
    }

    float xOffset = pointerCoords[0].x - originalEvent.getX();
    float yOffset = pointerCoords[0].y - originalEvent.getY();

    originalEvent.offsetLocation(xOffset, yOffset);
  }

  @VisibleForTesting
  public MotionEvent toMotionEvent(float density, PlatformViewTouch touch) {
    MotionEventTracker.MotionEventId motionEventId =
        MotionEventTracker.MotionEventId.from(touch.motionEventId);
    MotionEvent trackedEvent = motionEventTracker.pop(motionEventId);

    // Pointer coordinates in the tracked events are global to FlutterView
    // The framework converts them to be local to a widget, given that
    // motion events operate on local coords, we need to replace these in the tracked
    // event with their local counterparts.
    // Compute this early so it can be used as input to translateNonVirtualDisplayMotionEvent.
    PointerCoords[] pointerCoords =
        parsePointerCoordsList(touch.rawPointerCoords, density)
            .toArray(new PointerCoords[touch.pointerCount]);

    if (trackedEvent != null) {
      // We have the original event, deliver it after offsetting as it will pass the verifiable
      // input check.
      translateMotionEvent(trackedEvent, pointerCoords);
      return trackedEvent;
    }
    // We don't have a reference to the original MotionEvent.
    // In this case we manually recreate a MotionEvent to be delivered. This MotionEvent
    // will fail the verifiable input check.
    PointerProperties[] pointerProperties =
        parsePointerPropertiesList(touch.rawPointerPropertiesList)
            .toArray(new PointerProperties[touch.pointerCount]);

    return MotionEvent.obtain(
        touch.downTime.longValue(),
        touch.eventTime.longValue(),
        touch.action,
        touch.pointerCount,
        pointerProperties,
        pointerCoords,
        touch.metaState,
        touch.buttonState,
        touch.xPrecision,
        touch.yPrecision,
        touch.deviceId,
        touch.edgeFlags,
        touch.source,
        touch.flags);
  }

  /**
   * Attaches this platform views controller to its input and output channels.
   *
   * @param context The base context that will be passed to embedded views created by this
   *     controller. This should be the context of the Activity hosting the Flutter application.
   * @param dartExecutor The dart execution context, which is used to set up a system channel.
   */
  public void attach(@Nullable Context context, @NonNull DartExecutor dartExecutor) {
    if (this.context != null) {
      throw new AssertionError(
          "A PlatformViewsController can only be attached to a single output target.\n"
              + "attach was called while the PlatformViewsController was already attached.");
    }
    this.context = context;
    // TODO(gmackall): We should remove this channel once hcpp has been enabled on existing
    //  platform view widgets.
    platformViewsChannel = new PlatformViewsChannel2(dartExecutor);
    platformViewsChannel.setPlatformViewsHandler(channelHandler);
  }

  /**
   * Detaches this platform views controller.
   *
   * <p>This is typically called when a Flutter applications moves to run in the background, or is
   * destroyed. After calling this the platform views controller will no longer listen to it's
   * previous messenger, and will not maintain references to the texture registry, context, and
   * messenger passed to the previous attach call.
   */
  @UiThread
  public void detach() {
    if (platformViewsChannel != null) {
      platformViewsChannel.setPlatformViewsHandler(null);
    }
    destroyOverlaySurface();
    platformViewsChannel = null;
    context = null;
  }

  /**
   * Attaches the controller to a {@link FlutterView}.
   *
   * <p>When {@link io.flutter.embedding.android.FlutterFragment} is used, this method is called
   * after the device rotates since the FlutterView is recreated after a rotation.
   */
  public void attachToView(@NonNull FlutterView newFlutterView) {
    flutterView = newFlutterView;
    boolean scheduleFrame = false;
    synchronized (transactionLock) {
      if (detachedFromView) {
        // Any frame still mid-submission from the detached interval cannot target this newly
        // attached view; invalidate it and schedule a replacement frame if any frame was dropped
        // while detached so static UIs render cleanly on newFlutterView.
        if (pendingFrameStarted || !pendingRasterTransactions.isEmpty()) {
          pendingFrameInvalidated = true;
        }
        scheduleFrame = droppedFrameWhileDetached || pendingFrameInvalidated;
        droppedFrameWhileDetached = false;
        detachedFromView = false;
      }
    }
    // If an overlay SurfaceControl already exists (e.g. created on the raster thread before view
    // attachment, or carried across a view swap), mark it for reparenting to the new view's root
    // SurfaceControl and schedule a frame so static UIs flush the reparent promptly.
    synchronized (overlayLock) {
      if (overlaySurfaceControl != null) {
        overlaySurfaceNeedsReparent = true;
        scheduleFrame = true;
      }
    }
    syncPendingOverlayState();
    if (scheduleFrame && flutterJNI != null && flutterJNI.isAttached()) {
      flutterJNI.scheduleFrame();
    }
    // Add wrapper for platform views that are composed at the view hierarchy level.
    for (int index = 0; index < platformViewParent.size(); index++) {
      final FlutterMutatorView view = platformViewParent.valueAt(index);
      flutterView.addView(view);
    }
    // Notify platform views that they are now attached to a FlutterView.
    for (int index = 0; index < platformViews.size(); index++) {
      final PlatformView view = platformViews.valueAt(index);
      view.onFlutterViewAttached(flutterView);
    }
  }

  /**
   * Detaches the controller from {@link FlutterView}.
   *
   * <p>When {@link io.flutter.embedding.android.FlutterFragment} is used, this method is called
   * when the device rotates since the FlutterView is detached from the fragment. The next time the
   * fragment needs to be displayed, a new Flutter view is created, so attachToView is called again.
   */
  public void detachFromView() {
    // Remove wrapper for platform views that are composed at the view hierarchy level.
    // Hide retained wrappers before removing them so a rejected/dropped hide frame cannot leave
    // an offstage platform view stuck visible when attachToView() re-adds the wrapper to the next
    // FlutterView; any view still composited will be set back to VISIBLE by
    // applyDisplayPlatformView().
    for (int index = 0; index < platformViewParent.size(); index++) {
      final FlutterMutatorView view = platformViewParent.valueAt(index);
      view.setVisibility(View.GONE);
      flutterView.removeView(view);
    }

    destroyOverlaySurface();
    flutterView = null;

    if (Build.VERSION.SDK_INT >= API_LEVELS.API_34) {
      dropTransactions();
    }

    // Notify that the platform view have been detached from FlutterView.
    for (int index = 0; index < platformViews.size(); index++) {
      final PlatformView view = platformViews.valueAt(index);
      view.onFlutterViewDetached();
    }
  }

  private void maybeInvokeOnFlutterViewAttached(PlatformView view) {
    if (flutterView == null) {
      Log.i(TAG, "null flutterView");
      // There is currently no FlutterView that we are attached to.
      return;
    }
    view.onFlutterViewAttached(flutterView);
  }

  @Override
  public void attachAccessibilityBridge(@NonNull AccessibilityBridge accessibilityBridge) {
    accessibilityEventsDelegate.setAccessibilityBridge(accessibilityBridge);
  }

  @Override
  public void detachAccessibilityBridge() {
    accessibilityEventsDelegate.setAccessibilityBridge(null);
  }

  /**
   * Attaches this controller to a text input plugin.
   *
   * <p>While a text input plugin is available, the platform views controller interacts with it to
   * facilitate delegation of text input connections to platform views.
   *
   * <p>A platform views controller should be attached to a text input plugin whenever it is
   * possible for the Flutter framework to receive text input.
   */
  public void attachTextInputPlugin(@NonNull TextInputPlugin textInputPlugin) {
    this.textInputPlugin = textInputPlugin;
  }

  /** Detaches this controller from the currently attached text input plugin. */
  public void detachTextInputPlugin() {
    textInputPlugin = null;
  }

  public PlatformViewRegistry getRegistry() {
    return registry;
  }

  /**
   * Invoked when the {@link io.flutter.embedding.engine.FlutterEngine} that owns this {@link
   * PlatformViewsController} detaches from JNI.
   */
  public void onDetachedFromJNI() {
    if (Build.VERSION.SDK_INT >= API_LEVELS.API_34) {
      dropTransactions();
    }
    disposeAllViews();
  }

  public void onPreEngineRestart() {
    disposeAllViews();
  }

  @Override
  @Nullable
  public View getPlatformViewById(int viewId) {
    final PlatformView platformView = platformViews.get(viewId);
    if (platformView == null) {
      return null;
    }
    return platformView.getView();
  }

  private void lockInputConnection(@NonNull VirtualDisplayController controller) {
    if (textInputPlugin == null) {
      return;
    }
    textInputPlugin.lockPlatformViewInputConnection();
    controller.onInputConnectionLocked();
  }

  private void unlockInputConnection(@NonNull VirtualDisplayController controller) {
    if (textInputPlugin == null) {
      return;
    }
    textInputPlugin.unlockPlatformViewInputConnection();
    controller.onInputConnectionUnlocked();
  }

  private static boolean validateDirection(int direction) {
    return direction == View.LAYOUT_DIRECTION_LTR || direction == View.LAYOUT_DIRECTION_RTL;
  }

  @SuppressWarnings("unchecked")
  private static List<PointerProperties> parsePointerPropertiesList(Object rawPropertiesList) {
    List<Object> rawProperties = (List<Object>) rawPropertiesList;
    List<PointerProperties> pointerProperties = new ArrayList<>();
    for (Object o : rawProperties) {
      pointerProperties.add(parsePointerProperties(o));
    }
    return pointerProperties;
  }

  @SuppressWarnings("unchecked")
  private static PointerProperties parsePointerProperties(Object rawProperties) {
    List<Object> propertiesList = (List<Object>) rawProperties;
    PointerProperties properties = new MotionEvent.PointerProperties();
    properties.id = (int) propertiesList.get(0);
    properties.toolType = (int) propertiesList.get(1);
    return properties;
  }

  @SuppressWarnings("unchecked")
  private static List<PointerCoords> parsePointerCoordsList(Object rawCoordsList, float density) {
    List<Object> rawCoords = (List<Object>) rawCoordsList;
    List<PointerCoords> pointerCoords = new ArrayList<>();
    for (Object o : rawCoords) {
      pointerCoords.add(parsePointerCoords(o, density));
    }
    return pointerCoords;
  }

  @SuppressWarnings("unchecked")
  private static PointerCoords parsePointerCoords(Object rawCoords, float density) {
    List<Object> coordsList = (List<Object>) rawCoords;
    PointerCoords coords = new MotionEvent.PointerCoords();
    coords.orientation = (float) (double) coordsList.get(0);
    coords.pressure = (float) (double) coordsList.get(1);
    coords.size = (float) (double) coordsList.get(2);
    coords.toolMajor = (float) ((double) coordsList.get(3) * density);
    coords.toolMinor = (float) ((double) coordsList.get(4) * density);
    coords.touchMajor = (float) ((double) coordsList.get(5) * density);
    coords.touchMinor = (float) ((double) coordsList.get(6) * density);
    coords.x = (float) ((double) coordsList.get(7) * density);
    coords.y = (float) ((double) coordsList.get(8) * density);
    return coords;
  }

  private float getDisplayDensity() {
    return context.getResources().getDisplayMetrics().density;
  }

  private int toPhysicalPixels(double logicalPixels) {
    return (int) Math.round(logicalPixels * getDisplayDensity());
  }

  private int toLogicalPixels(double physicalPixels, float displayDensity) {
    return (int) Math.round(physicalPixels / displayDensity);
  }

  private int toLogicalPixels(double physicalPixels) {
    return toLogicalPixels(physicalPixels, getDisplayDensity());
  }

  private void disposeAllViews() {
    while (platformViews.size() > 0) {
      final int viewId = platformViews.keyAt(0);
      // Dispose deletes the entry from platformViews and clears associated resources.
      channelHandler.dispose(viewId);
    }
  }

  /**
   * Disposes a single
   *
   * @param viewId the PlatformView ID.
   */
  @VisibleForTesting
  public void disposePlatformView(int viewId) {
    channelHandler.dispose(viewId);
  }

  @VisibleForTesting
  FlutterMutatorView getPlatformViewParent(int viewId) {
    return platformViewParent.get(viewId);
  }

  /**
   * Initializes a platform view and adds it to the view hierarchy.
   *
   * @param viewId The view ID. This member is not intended for public use, and is only visible for
   *     testing.
   */
  @VisibleForTesting
  boolean initializePlatformViewIfNeeded(int viewId) {
    final PlatformView platformView = platformViews.get(viewId);
    if (platformView == null) {
      return false;
    }
    if (platformViewParent.get(viewId) != null) {
      return true;
    }
    if (flutterView == null) {
      return false;
    }
    final View embeddedView = platformView.getView();
    if (embeddedView == null) {
      throw new IllegalStateException(
          "PlatformView#getView() returned null, but an Android view reference was expected.");
    }
    if (embeddedView.getParent() != null) {
      throw new IllegalStateException(
          "The Android view returned from PlatformView#getView() was already added to a parent"
              + " view.");
    }
    final Context viewContext = context != null ? context : flutterView.getContext();
    if (viewContext == null) {
      return false;
    }
    final FlutterMutatorView parentView =
        new FlutterMutatorView(
            viewContext,
            viewContext.getResources().getDisplayMetrics().density,
            androidTouchProcessor);

    parentView.setOnDescendantFocusChangeListener(
        (view, hasFocus) -> {
          if (hasFocus) {
            if (platformViewsChannel != null) {
              platformViewsChannel.invokeViewFocused(viewId);
            }
          } else if (textInputPlugin != null) {
            textInputPlugin.clearPlatformViewClient(viewId);
          }
        });

    platformViewParent.put(viewId, parentView);

    // Accessibility in the embedded view is initially disabled because if a Flutter app disabled
    // accessibility in the first frame, the embedding won't receive an update to disable
    // accessibility since the embedding never received an update to enable it.
    // The AccessibilityBridge keeps track of the accessibility nodes, and handles the deltas when
    // the framework sends a new a11y tree to the embedding.
    // To prevent races, the framework populate the SemanticsNode after the platform view has been
    // created.
    embeddedView.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);

    parentView.addView(embeddedView);
    flutterView.addView(parentView);
    return true;
  }

  public void attachToFlutterRenderer(@NonNull FlutterRenderer flutterRenderer) {
    androidTouchProcessor =
        new AndroidTouchProcessor(flutterRenderer, /* trackMotionEvents= */ true);
  }

  /**
   * Called when a platform view id displayed in the current frame.
   *
   * @param viewId The ID of the platform view.
   * @param x The left position relative to {@code FlutterView}.
   * @param y The top position relative to {@code FlutterView}.
   * @param width The width of the platform view.
   * @param height The height of the platform view.
   * @param viewWidth The original width of the platform view before applying the mutator stack.
   * @param viewHeight The original height of the platform view before applying the mutator stack.
   * @param mutatorsStack The mutator stack. This member is not intended for public use, and is only
   *     visible for testing.
   */
  @RequiresApi(API_LEVELS.API_34)
  public void onDisplayPlatformView(
      int viewId,
      int x,
      int y,
      int width,
      int height,
      int viewWidth,
      int viewHeight,
      @NonNull FlutterMutatorsStack mutatorsStack) {
    flushCompletedTraversalIfNeeded();
    if (isDeferringFrame()) {
      ensureFrameInProgress("onDisplayPlatformView()");
      pendingViewOps.add(
          () ->
              applyDisplayPlatformView(
                  viewId, x, y, width, height, viewWidth, viewHeight, mutatorsStack));
      return;
    }
    applyDisplayPlatformView(viewId, x, y, width, height, viewWidth, viewHeight, mutatorsStack);
  }

  @RequiresApi(API_LEVELS.API_34)
  private void applyDisplayPlatformView(
      int viewId,
      int x,
      int y,
      int width,
      int height,
      int viewWidth,
      int viewHeight,
      @NonNull FlutterMutatorsStack mutatorsStack) {
    if (flutterView == null || !initializePlatformViewIfNeeded(viewId)) {
      return;
    }

    final FlutterMutatorView parentView = platformViewParent.get(viewId);
    parentView.readyToDisplay(mutatorsStack, x, y, width, height);
    parentView.setVisibility(View.VISIBLE);
    parentView.bringToFront();

    final FrameLayout.LayoutParams layoutParams =
        new FrameLayout.LayoutParams(viewWidth, viewHeight, Gravity.LEFT | Gravity.TOP);
    final View view = platformViews.get(viewId).getView();
    if (view != null) {
      view.setLayoutParams(layoutParams);
      view.bringToFront();
      if (view instanceof SurfaceView) {
        maybeApplyClipToSurfaceView((SurfaceView) view, x, y, width, height, mutatorsStack, viewId);
      }
    }
  }

  @RequiresApi(API_LEVELS.API_34)
  private void maybeApplyClipToSurfaceView(
      SurfaceView surfaceView,
      int x,
      int y,
      int width,
      int height,
      FlutterMutatorsStack mutatorsStack,
      int viewId) {
    // 1. CALCULATE THE FINAL RECT (RECT, RRECT, PATH, TRANSFORM)
    // We start with the view's final on-screen bounds.
    RectF screenRectF = new RectF(x, y, x + width, y + height);
    Rect screenRect = new Rect();
    screenRectF.roundOut(screenRect);

    List<Path> clippingPaths = mutatorsStack.getFinalClippingPaths();

    if (clippingPaths != null && !clippingPaths.isEmpty()) {
      RectF pathBounds = new RectF();
      for (Path path : clippingPaths) {
        // Compute the axis-aligned bounding box of the path.
        path.computeBounds(pathBounds, true);

        // Round out to ensure we cover the pixels (ceil/floor logic).
        Rect pathRectInt = new Rect();
        pathBounds.roundOut(pathRectInt);

        // Intersect the current visible area with this clip.
        // If the path is a complex shape (star, rounded rect), this
        // constrains the surface to the bounding box of that shape.
        boolean anyIntersection = screenRect.intersect(pathRectInt);
        if (!anyIntersection) {
          screenRect.setEmpty();
          break;
        }
      }
    }

    // 2. CONVERT TO LOCAL SURFACE COORDINATES
    // SurfaceControl.setCrop expects coordinates relative to the Surface (0,0).
    // We shift the calculated screen-space rect by the view's origin (-x, -y).
    screenRect.offset(-x, -y);
    if (screenRect.width() < 0 || screenRect.height() < 0) {
      screenRect.setEmpty();
    }

    // 3. APPLY EITHER IN TIME, OR AS A CALLBACK
    // If the widget tree recently changed, the SurfaceControl will likely be null.
    // So apply via a SurfaceHolder.Callback(). Otherwise, apply via standard
    // transaction apis.
    float opacity = mutatorsStack.getFinalOpacity();
    SurfaceControl sc = surfaceView.getSurfaceControl();
    if (sc == null) {
      final PendingSurfaceClip existing = pendingSurfaceClips.get(viewId);
      if (existing != null) {
        if (existing.surfaceView == surfaceView) {
          existing.opacity = opacity;
          existing.crop.set(screenRect);
          return;
        }
        existing.removeCallback();
        pendingSurfaceClips.remove(viewId);
      }
      final PendingSurfaceClip pending = new PendingSurfaceClip(surfaceView, opacity, screenRect);
      final SurfaceHolder.Callback cb = createSurfaceClipCallback(pending, viewId);
      pending.callback = cb;
      pendingSurfaceClips.put(viewId, pending);
      surfaceView.getHolder().addCallback(cb);
      return;
    }
    if (!sc.isValid()) {
      final PendingSurfaceClip existing = pendingSurfaceClips.get(viewId);
      if (existing != null && existing.surfaceView == surfaceView) {
        existing.opacity = opacity;
        existing.crop.set(screenRect);
      }
      Log.i(
          TAG,
          "Skipping applying clip to SurfaceView: "
              + surfaceView.getId()
              + " because it has an invalid SurfaceControl.");
      return;
    }
    final PendingSurfaceClip existing = pendingSurfaceClips.get(viewId);
    if (existing != null) {
      existing.removeCallback();
      pendingSurfaceClips.remove(viewId);
    }
    SurfaceControl.Transaction tx =
        platformTransaction().setAlpha(sc, opacity).setCrop(sc, screenRect);
  }

  @RequiresApi(API_LEVELS.API_34)
  private SurfaceHolder.Callback createSurfaceClipCallback(
      @NonNull final PendingSurfaceClip pending, final int viewId) {
    final SurfaceView surfaceView = pending.surfaceView;
    return new SurfaceHolder.Callback() {
      @Override
      public void surfaceCreated(@NonNull SurfaceHolder holder) {
        final PlatformView platformView = platformViews.get(viewId);
        if (pendingSurfaceClips.get(viewId) != pending
            || platformView == null
            || platformView.getView() != surfaceView) {
          pending.removeCallback();
          return;
        }
        SurfaceControl surfaceControl = surfaceView.getSurfaceControl();
        if (surfaceControl != null && surfaceControl.isValid()) {
          try (SurfaceControl.Transaction tx = newTransaction()) {
            tx.setAlpha(surfaceControl, pending.opacity).setCrop(surfaceControl, pending.crop);
            final AttachedSurfaceControl rootSurfaceControl =
                flutterView == null ? null : flutterView.getRootSurfaceControl();
            if (rootSurfaceControl != null) {
              flutterView.invalidate();
              rootSurfaceControl.applyTransactionOnDraw(tx);
            } else {
              tx.apply();
            }
          }
        } else {
          Log.i(
              TAG,
              "Failed to apply clipping to SurfaceView: "
                  + surfaceView.getId()
                  + " - the SurfaceControl was null or invalid during surfaceCreated callback.");
        }
        // The clip transaction above is applied immediately, but the captured opacity and bounds
        // may already be stale by the time surfaceCreated fires. Schedule a frame so the next
        // pass refreshes them if needed (see https://github.com/flutter/flutter/issues/175546).
        if (flutterJNI != null && flutterJNI.isAttached()) {
          flutterJNI.scheduleFrame();
        }
        pendingSurfaceClips.remove(viewId);
        pending.removeCallback();
      }

      @Override
      public void surfaceChanged(
          @NonNull SurfaceHolder holder, int format, int width, int height) {}

      @Override
      public void surfaceDestroyed(@NonNull SurfaceHolder holder) {
        if (pendingSurfaceClips.get(viewId) == pending) {
          pendingSurfaceClips.remove(viewId);
        }
        pending.removeCallback();
      }
    };
  }

  public void hidePlatformView(int viewId) {
    if (Build.VERSION.SDK_INT >= API_LEVELS.API_34) {
      flushCompletedTraversalIfNeeded();
    }
    if (isDeferringFrame()) {
      // Only the deferred branch enqueues into pendingViewOps (which requires onEndFrame() to
      // flush); the immediate branch flips View visibility directly without using
      // platformTransaction().
      ensureFrameInProgress("hidePlatformView()");
      pendingViewOps.add(() -> applyHidePlatformView(viewId));
      return;
    }
    applyHidePlatformView(viewId);
  }

  private void applyHidePlatformView(int viewId) {
    final FlutterMutatorView parentView = platformViewParent.get(viewId);
    if (parentView == null) {
      return;
    }
    parentView.setVisibility(View.GONE);
  }

  /**
   * If this controller is currently inside a deferred frame (between {@link #onBeginFrame} and
   * {@link #swapTransactions()} while waiting for a prior Choreographer traversal or direct-routed
   * SurfaceControl commits), records {@code op} so only the latest surface-view resize executes on
   * replay atomically with the frame's other View mutations and transaction.
   *
   * <p>When invoked outside a frame (for example, an out-of-frame initial resize callback), returns
   * {@code false} so the caller executes {@code op} immediately rather than stranding it.
   *
   * @return {@code true} if {@code op} was enqueued, or {@code false} if the caller should execute
   *     it immediately.
   */
  @UiThread
  @RequiresApi(API_LEVELS.API_34)
  public boolean deferResizeOperationIfNeeded(@NonNull Runnable op) {
    flushCompletedTraversalIfNeeded();
    if (frameInProgress && isDeferringFrame()) {
      pendingResizeOp = op;
      return true;
    }
    return false;
  }

  /**
   * Starts the platform-thread half of a frame.
   *
   * <p>The engine calls this before it displays or hides platform views and the overlay for a
   * frame, and follows up with {@link #swapTransactions()} and {@link #onEndFrame()}. Mutations
   * recorded through {@link #platformTransaction()} or deferred into {@code pendingViewOps} in
   * between are applied together with the frame's swapchain buffers.
   */
  @VisibleForTesting
  @UiThread
  @RequiresApi(API_LEVELS.API_34)
  public void onBeginFrame() {
    onBeginFrame(/* waitForDirectCommit= */ false, UNTRACKED_FRAME_ID);
  }

  @VisibleForTesting
  @UiThread
  @RequiresApi(API_LEVELS.API_34)
  public void onBeginFrame(boolean waitForDirectCommit) {
    onBeginFrame(waitForDirectCommit, UNTRACKED_FRAME_ID);
  }

  /**
   * Starts the platform-thread half of a frame.
   *
   * <p>When {@code frameId} is non-zero and was sealed before the most recent {@link
   * #dropTransactions()} (for example, a stale platform task posted before detach that runs after
   * an immediate re-attach), this method accounts for the dropped frame once and returns {@code
   * false} so the caller skips stale View mutations and {@link #swapTransactions()}/{@link
   * #onEndFrame()}.
   *
   * <p>When {@code waitForDirectCommit} is {@code true}, direct-routed swapchain transactions are
   * still uncommitted in SurfaceFlinger; all View mutations and the frame's transaction are
   * deferred into {@link #queuedFrame} until {@link #onDirectTransactionsCommitted()} fires (unless
   * the view is detached / has no root {@link AttachedSurfaceControl}, in which case {@link
   * #onEndFrame()} will discard the transaction immediately).
   */
  @UiThread
  @RequiresApi(API_LEVELS.API_34)
  public boolean onBeginFrame(boolean waitForDirectCommit, long frameId) {
    flushCompletedTraversalIfNeeded();
    if (frameId != UNTRACKED_FRAME_ID) {
      final boolean stale;
      synchronized (transactionLock) {
        stale = frameId < minValidRasterFrameId;
      }
      if (stale) {
        notifyEndFrameTransactionCommitted(1);
        return false;
      }
    }
    activeFrameId = frameId;
    if (waitForDirectCommit) {
      if (flutterView != null && flutterView.getRootSurfaceControl() != null) {
        waitingForDirectCommit = true;
      }
    } else if (waitingForDirectCommit) {
      // All prior direct transactions have already committed (their posted wakeup task may still
      // be queued behind this frame's task); flush any deferred frame before starting this one.
      onDirectTransactionsCommitted();
    }
    frameInProgress = true;
    return true;
  }

  /**
   * Called on the platform thread once all prior direct-routed swapchain transactions have been
   * committed by SurfaceFlinger.
   */
  @UiThread
  @RequiresApi(API_LEVELS.API_34)
  public void onDirectTransactionsCommitted() {
    flushCompletedTraversalIfNeeded();
    waitingForDirectCommit = false;
    if (frameStagedForTraversal || queuedFrame == null) {
      return;
    }
    replayQueuedFrame();
  }

  private boolean isDeferringFrame() {
    return frameStagedForTraversal || waitingForDirectCommit;
  }

  @UiThread
  @RequiresApi(API_LEVELS.API_34)
  public void onEndFrame() {
    flushCompletedTraversalIfNeeded();
    if (isDeferringFrame()) {
      if (queuedFrame == null) {
        queuedFrame = new QueuedFrame();
      }
      queuedFrame.viewOps.addAll(pendingViewOps);
      pendingViewOps.clear();
      if (pendingResizeOp != null) {
        queuedFrame.resizeOp = pendingResizeOp;
        pendingResizeOp = null;
      }
      if (activePlatformTransaction != null) {
        if (queuedFrame.platformTransaction == null) {
          queuedFrame.platformTransaction = activePlatformTransaction;
        } else {
          queuedFrame.platformTransaction =
              queuedFrame.platformTransaction.merge(activePlatformTransaction);
          activePlatformTransaction.close();
        }
        activePlatformTransaction = null;
      }
      queuedFrame.rasterTransactions.addAll(activeRasterTransactions);
      activeRasterTransactions.clear();
      queuedFrame.frameCount++;
      return;
    }

    commitActiveFrame(/* committedFrameCount= */ 1);
  }

  @UiThread
  @RequiresApi(API_LEVELS.API_34)
  private void commitActiveFrame(int committedFrameCount) {
    final SurfaceControl.Transaction platformTx = activePlatformTransaction;
    activePlatformTransaction = null;
    final ArrayList<PublishedTransaction> rasterTransactionsToCommit =
        new ArrayList<>(activeRasterTransactions);
    activeRasterTransactions.clear();

    // Use a fresh destination so cleanup cannot close a raster input still in native use.
    // Bypass newTransaction(), which tests may override to return an existing input.
    SurfaceControl.Transaction tx = new SurfaceControl.Transaction();
    if (platformTx != null) {
      tx = tx.merge(platformTx);
      platformTx.close();
    }
    for (PublishedTransaction published : rasterTransactionsToCommit) {
      tx = tx.merge(published.transaction);
    }

    // The view or its window may detach before this posted frame runs.
    final AttachedSurfaceControl rootSurfaceControl =
        flutterView == null ? null : flutterView.getRootSurfaceControl();
    if (rootSurfaceControl == null) {
      if (platformTx != null) {
        synchronized (overlayLock) {
          if (overlaySurfaceControl != null && overlaySurfaceVisible != null) {
            overlaySurfaceNeedsVisibilitySync = true;
          }
        }
      }
      // Report pending overlay work before releasing uncommitted platform frame counts so the
      // raster thread cannot transition to Route::kDirect and strand the pending sync.
      syncPendingOverlayState();
      // Release the unapplied transaction and its owned fence FDs, and retire native completion
      // handles whose OnComplete callbacks will never fire. Nothing will ever commit, so report
      // the frame(s) as done right away or the engine would keep routing frames here.
      tx.close();
      cancelRasterTransactionHandles(rasterTransactionsToCommit);
      notifyEndFrameTransactionCommitted(committedFrameCount);
      return;
    }

    synchronized (overlayLock) {
      if (overlaySurfaceControl != null) {
        tx = reparentOverlaySurfaceIfNeeded(tx, rootSurfaceControl);
        if (overlaySurfaceNeedsVisibilitySync && overlaySurfaceVisible != null) {
          tx.setVisibility(overlaySurfaceControl, overlaySurfaceVisible);
          overlaySurfaceNeedsVisibilitySync = false;
        }
      }
    }
    syncPendingOverlayState();

    flutterView.invalidate();
    // ViewRootImpl merges tx into its pending draw transaction, and merging carries the listener
    // along, so this must be registered before applyTransactionOnDraw(). ViewRootImpl normally
    // applies that merged transaction on the next draw or its pending-transaction fallback during
    // a later traversal. If the window stops traversing or ViewRootImpl is torn down while the
    // transaction is still pending, the listener may not fire; in that case the engine degrades
    // fail-safely to keeping subsequent frames on the platform route.
    // TODO(gmackall): Consider recovering a leaked uncommitted count when a new window attaches.
    // Resolve the main Handler on the UI thread before handing its post method to the
    // binder-thread listener.
    final Handler handler = getMainHandler();
    tx.addTransactionCommittedListener(
        handler::post, () -> notifyEndFrameTransactionCommitted(committedFrameCount));
    rootSurfaceControl.applyTransactionOnDraw(tx);
    // Defer the next frame until this Choreographer traversal finishes so its View mutations do
    // not overwrite this frame's layout before draw. If the traversal skips drawing (e.g. a
    // pre-draw listener cancels draw), the next commit merges into ViewRootImpl's still-pending
    // transaction (falling back to mailbox replacement).
    if (shouldDeferUntilNextTraversal()) {
      frameStagedForTraversal = true;
      choreographerCallbackFired = false;
      Choreographer.getInstance().postFrameCallback(traversalFrameCallback);
    }
  }

  /**
   * Tells the engine that {@code count} frames that went through {@link #onEndFrame()} are no
   * longer pending, so the raster thread may stop routing swapchain frames through here once all
   * outstanding platform frames have completed.
   */
  @UiThread
  private void notifyEndFrameTransactionCommitted(int count) {
    if (flutterJNI == null || count <= 0) {
      // Tests drive the transaction plumbing without an engine.
      return;
    }
    flutterJNI.onEndFrameTransactionCommitted(count);
  }

  /**
   * Synchronizes whether any overlay reparent or visibility re-sync is pending to native so {@code
   * SurfaceTransactionRouter} keeps routing frames through the platform thread until the pending
   * overlay work lands in {@link #commitActiveFrame(int)} or the overlay is destroyed.
   *
   * <p>Must never be called while holding {@link #overlayLock}.
   */
  @UiThread
  private void syncPendingOverlayState() {
    final boolean pending;
    synchronized (overlayLock) {
      pending =
          overlaySurfaceControl != null
              && (overlaySurfaceNeedsReparent || overlaySurfaceNeedsVisibilitySync);
    }
    if (flutterJNI == null || pending == lastReportedPendingOverlaySync) {
      return;
    }
    lastReportedPendingOverlaySync = pending;
    flutterJNI.setHasPendingOverlaySync(pending);
  }

  /**
   * Retires native completion handles for published raster transactions whose merged container has
   * already been closed without being applied.
   */
  private void cancelRasterTransactionHandles(@NonNull List<PublishedTransaction> transactions) {
    for (PublishedTransaction published : transactions) {
      final long handle = published.cancelHandle;
      published.cancelHandle = 0L;
      if (handle != 0L && flutterJNI != null) {
        flutterJNI.cancelUnappliedTransaction(handle);
      }
    }
  }

  /**
   * Discards published raster transactions that will never be applied: merges them into a fresh
   * temporary transaction and closes that temporary transaction (releasing buffer refs and acquire
   * fence FDs without calling {@code close()} on the raster inputs themselves), then retires their
   * native completion handles.
   */
  @RequiresApi(API_LEVELS.API_34)
  private void discardRasterTransactions(@NonNull List<PublishedTransaction> transactions) {
    if (transactions.isEmpty()) {
      return;
    }
    try (SurfaceControl.Transaction discardTx = new SurfaceControl.Transaction()) {
      for (PublishedTransaction published : transactions) {
        discardTx.merge(published.transaction);
      }
    }
    cancelRasterTransactionHandles(transactions);
    transactions.clear();
  }

  @UiThread
  private Handler getMainHandler() {
    if (mainHandler == null) {
      mainHandler = new Handler(Looper.getMainLooper());
    }
    return mainHandler;
  }

  @VisibleForTesting
  boolean shouldDeferUntilNextTraversal() {
    return flutterView != null && flutterView.isAttachedToWindow();
  }

  /**
   * Flushes a completed Choreographer traversal if the native ALooper callback for the next frame
   * runs inside {@code MessageQueue.nativePollOnce()} before the Java handler message posted by
   * {@link #traversalFrameCallback} is dispatched.
   */
  @UiThread
  @RequiresApi(API_LEVELS.API_34)
  private void flushCompletedTraversalIfNeeded() {
    if (frameStagedForTraversal && choreographerCallbackFired) {
      onTraversalComplete();
    }
  }

  @UiThread
  @RequiresApi(API_LEVELS.API_34)
  private void onTraversalComplete() {
    frameStagedForTraversal = false;
    choreographerCallbackFired = false;
    if (mainHandler != null) {
      mainHandler.removeCallbacks(traversalCompleteRunnable);
    }
    if (waitingForDirectCommit || queuedFrame == null) {
      return;
    }
    replayQueuedFrame();
  }

  @UiThread
  @RequiresApi(API_LEVELS.API_34)
  private void replayQueuedFrame() {
    final QueuedFrame next = queuedFrame;
    queuedFrame = null;

    final SurfaceControl.Transaction savedPendingPlatformTx = pendingPlatformTransaction;
    final SurfaceControl.Transaction savedActivePlatformTx = activePlatformTransaction;
    final ArrayList<PublishedTransaction> savedActiveRasterTxs =
        activeRasterTransactions.isEmpty() ? null : new ArrayList<>(activeRasterTransactions);
    final boolean previousFrameInProgress = frameInProgress;
    pendingPlatformTransaction = next.platformTransaction;
    activePlatformTransaction = null;
    activeRasterTransactions.clear();
    frameInProgress = true;
    try {
      if (next.resizeOp != null) {
        next.resizeOp.run();
      }
      for (Runnable op : next.viewOps) {
        op.run();
      }
      activePlatformTransaction = pendingPlatformTransaction;
      pendingPlatformTransaction = null;
      // Restore before commitActiveFrame() on the normal path (the finally block also restores
      // on exception).
      frameInProgress = previousFrameInProgress;
      activeRasterTransactions.addAll(next.rasterTransactions);
      next.rasterTransactions.clear();
      commitActiveFrame(next.frameCount);
    } finally {
      if (pendingPlatformTransaction != null) {
        pendingPlatformTransaction.close();
      }
      pendingPlatformTransaction = savedPendingPlatformTx;
      if (activePlatformTransaction != null) {
        activePlatformTransaction.close();
      }
      activePlatformTransaction = savedActivePlatformTx;
      if (!next.rasterTransactions.isEmpty()) {
        discardRasterTransactions(next.rasterTransactions);
      }
      if (!activeRasterTransactions.isEmpty()) {
        discardRasterTransactions(activeRasterTransactions);
      }
      if (savedActiveRasterTxs != null) {
        activeRasterTransactions.addAll(savedActiveRasterTxs);
      }
      frameInProgress = previousFrameInProgress;
    }
  }

  @UiThread
  @RequiresApi(API_LEVELS.API_34)
  public void swapTransactions() {
    flushCompletedTraversalIfNeeded();
    discardRasterTransactions(activeRasterTransactions);
    final ArrayList<PublishedTransaction> staleTransactions = new ArrayList<>();
    synchronized (transactionLock) {
      if (activeFrameId == UNTRACKED_FRAME_ID) {
        final PendingRasterFrame frameBatch = pendingRasterFrames.pollFirst();
        if (frameBatch != null) {
          activeRasterTransactions.addAll(frameBatch.transactions);
        }
      } else {
        while (!pendingRasterFrames.isEmpty()
            && pendingRasterFrames.peekFirst().frameId < activeFrameId) {
          staleTransactions.addAll(pendingRasterFrames.pollFirst().transactions);
        }
        if (!pendingRasterFrames.isEmpty()
            && pendingRasterFrames.peekFirst().frameId == activeFrameId) {
          activeRasterTransactions.addAll(pendingRasterFrames.pollFirst().transactions);
        }
      }
    }
    discardRasterTransactions(staleTransactions);
    activeFrameId = UNTRACKED_FRAME_ID;

    if (activePlatformTransaction != null) {
      // Discard a platform transaction whose onEndFrame() never ran.
      activePlatformTransaction.close();
      synchronized (overlayLock) {
        if (overlaySurfaceControl != null && overlaySurfaceVisible != null) {
          overlaySurfaceNeedsVisibilitySync = true;
        }
      }
      syncPendingOverlayState();
    }
    activePlatformTransaction = pendingPlatformTransaction;
    pendingPlatformTransaction = null;
    // Anything recorded from here on would only be picked up by the next swap.
    frameInProgress = false;
  }

  /**
   * Discards the transaction state of the view that just detached.
   *
   * <p>Platform transactions are closed here: they only touch SurfaceControls that this detach
   * invalidates, including the overlay that {@link #destroyOverlaySurface()} just released, and
   * nothing outside the platform thread references them. Published raster transactions are merged
   * into a temporary transaction that is closed (never closing the raster inputs directly) and
   * their native completion handles are retired so native swapchain state cannot leak.
   */
  @UiThread
  @RequiresApi(API_LEVELS.API_34)
  private void dropTransactions() {
    frameStagedForTraversal = false;
    choreographerCallbackFired = false;
    waitingForDirectCommit = false;
    frameInProgress = false;
    activeFrameId = UNTRACKED_FRAME_ID;
    pendingViewOps.clear();
    pendingResizeOp = null;
    Choreographer.getInstance().removeFrameCallback(traversalFrameCallback);
    if (mainHandler != null) {
      mainHandler.removeCallbacks(traversalCompleteRunnable);
    }
    int droppedQueuedFrames = 0;
    final ArrayList<PublishedTransaction> rasterTransactionsToDiscard = new ArrayList<>();
    if (queuedFrame != null) {
      droppedQueuedFrames = queuedFrame.frameCount;
      if (queuedFrame.platformTransaction != null) {
        queuedFrame.platformTransaction.close();
      }
      rasterTransactionsToDiscard.addAll(queuedFrame.rasterTransactions);
      queuedFrame.rasterTransactions.clear();
      queuedFrame = null;
    }
    rasterTransactionsToDiscard.addAll(activeRasterTransactions);
    activeRasterTransactions.clear();
    synchronized (transactionLock) {
      // Advance the minimum valid frameId so any platform task sealed before this drop is rejected
      // on entry to onBeginFrame(), even if the controller immediately re-attaches and seals new
      // frames before that stale task runs. Also invalidate any raster frame currently
      // mid-submission so its remaining publications are discarded and its seal returns
      // STALE_FRAME_ID instead of landing on a new attachment.
      minValidRasterFrameId = nextRasterFrameId;
      if (!detachedFromView) {
        detachedFromView = true;
        droppedFrameWhileDetached = false;
      }
      if (pendingFrameStarted || !pendingRasterTransactions.isEmpty()) {
        pendingFrameInvalidated = true;
      }
      for (PendingRasterFrame frameBatch : pendingRasterFrames) {
        rasterTransactionsToDiscard.addAll(frameBatch.transactions);
      }
      pendingRasterFrames.clear();
      rasterTransactionsToDiscard.addAll(pendingRasterTransactions);
      pendingRasterTransactions.clear();
    }
    discardRasterTransactions(rasterTransactionsToDiscard);

    if (activePlatformTransaction != null) {
      activePlatformTransaction.close();
      activePlatformTransaction = null;
    }
    if (pendingPlatformTransaction != null) {
      pendingPlatformTransaction.close();
      pendingPlatformTransaction = null;
    }
    if (droppedQueuedFrames > 0) {
      // Deferred frames already completed onEndFrame() and were never handed to ViewRootImpl, so
      // no TransactionCommittedListener will ever fire for them. Report them now so the engine
      // does not remain stuck on the platform route after a later re-attach.
      notifyEndFrameTransactionCommitted(droppedQueuedFrames);
    }
  }

  @UiThread
  private void ensureFrameInProgress(String caller) {
    if (frameInProgress) {
      return;
    }
    // Pending platform-thread mutations are only picked up by the next swapTransactions() /
    // onEndFrame(), and the engine only routes a frame through the platform thread when it expects
    // View state to change. A mutation recorded outside of a frame would therefore sit here until
    // some later frame happens to come this way, which may be never. Out-of-frame mutations must
    // be applied on their own instead, see createSurfaceClipCallback().
    final String message =
        caller
            + " called outside of a frame; the mutation will not be applied"
            + " until the next frame that goes through the platform thread.";
    if (BuildConfig.DEBUG) {
      // Deliberately fail fast in debug builds; JNI callers turn this into a native abort via
      // FML_CHECK(CheckException(env)).
      throw new IllegalStateException(message);
    }
    Log.e(TAG, message);
  }

  @UiThread
  @RequiresApi(API_LEVELS.API_34)
  private SurfaceControl.Transaction platformTransaction() {
    ensureFrameInProgress("platformTransaction()");
    if (pendingPlatformTransaction == null) {
      pendingPlatformTransaction = newTransaction();
    }
    return pendingPlatformTransaction;
  }

  /**
   * Allocates a transaction for the raster thread without making it visible to the platform thread.
   *
   * <p>The native caller continues to write into the transaction after this returns (setting the
   * buffer and the completion callback). Publishing it here would let {@link #swapTransactions()}
   * and {@link #onEndFrame()} merge and close it while those writes are in flight. The caller must
   * call {@link #publishTransaction} once it is done writing.
   *
   * <p>This is only called when HCPP is active, which is gated on API 34+ in the engine (both
   * {@code kMinAPILevelHCPP} and the AHB swapchain's {@code CreateTransactionCB} require API 34+,
   * where {@code ASurfaceTransaction_fromJava} was introduced).
   */
  // Called from the raster thread through FlutterJNI.
  @RequiresApi(API_LEVELS.API_34)
  public SurfaceControl.Transaction createUnpublishedTransaction() {
    synchronized (transactionLock) {
      pendingFrameStarted = true;
      if (detachedFromView) {
        pendingFrameInvalidated = true;
        droppedFrameWhileDetached = true;
      }
    }
    return newTransaction();
  }

  /**
   * Publishes a transaction returned by {@link #createUnpublishedTransaction()} now that the caller
   * has finished writing into it.
   *
   * <p>Like {@link #createUnpublishedTransaction()}, this is only reachable on API 34+ because HCPP
   * and the native transaction callback are gated on API 34+.
   */
  // Called from the raster thread through FlutterJNI.
  @RequiresApi(API_LEVELS.API_34)
  public void publishTransaction(SurfaceControl.Transaction tx) {
    publishTransaction(tx, /* cancelHandle= */ 0L);
  }

  // Called from the raster thread through FlutterJNI.
  @RequiresApi(API_LEVELS.API_34)
  public void publishTransaction(SurfaceControl.Transaction tx, long cancelHandle) {
    if (tx == null) {
      if (cancelHandle != 0L && flutterJNI != null) {
        flutterJNI.cancelUnappliedTransaction(cancelHandle);
      }
      return;
    }
    final PublishedTransaction published = new PublishedTransaction(tx, cancelHandle);
    final boolean discardImmediately;
    synchronized (transactionLock) {
      if (detachedFromView || pendingFrameInvalidated) {
        pendingFrameInvalidated = true;
        if (detachedFromView) {
          droppedFrameWhileDetached = true;
        }
        discardImmediately = true;
      } else {
        discardImmediately = false;
        pendingFrameStarted = true;
        pendingRasterTransactions.add(published);
      }
    }
    if (discardImmediately) {
      final ArrayList<PublishedTransaction> single = new ArrayList<>(1);
      single.add(published);
      discardRasterTransactions(single);
    }
  }

  /**
   * Seals the transactions published through {@link #publishTransaction} during the current raster
   * frame into a single batch for the next {@link #swapTransactions()} call.
   *
   * <p>The raster thread may begin or complete the next frame before the platform thread runs the
   * task posted by {@code SubmitFlutterView}. Queuing one batch per raster frame keeps {@link
   * #swapTransactions()} from draining transactions that belong to a later frame.
   */
  // Called from the raster thread through FlutterJNI.
  @RequiresApi(API_LEVELS.API_34)
  public long sealFrameTransactions() {
    final ArrayList<PublishedTransaction> toDiscard;
    final long frameId;
    synchronized (transactionLock) {
      pendingFrameStarted = false;
      if (pendingFrameInvalidated || detachedFromView) {
        if (detachedFromView) {
          droppedFrameWhileDetached = true;
        }
        pendingFrameInvalidated = false;
        toDiscard = new ArrayList<>(pendingRasterTransactions);
        pendingRasterTransactions.clear();
        frameId = STALE_FRAME_ID;
      } else {
        toDiscard = null;
        frameId = nextRasterFrameId++;
        pendingRasterFrames.addLast(
            new PendingRasterFrame(frameId, new ArrayList<>(pendingRasterTransactions)));
        pendingRasterTransactions.clear();
      }
    }
    if (toDiscard != null && !toDiscard.isEmpty()) {
      discardRasterTransactions(toDiscard);
    }
    return frameId;
  }

  /**
   * Discards and retires any unsealed transactions published during a raster frame that failed to
   * submit cleanly, so they cannot leak into a subsequent frame's batch.
   */
  // Called from the raster thread through FlutterJNI.
  @RequiresApi(API_LEVELS.API_34)
  public void discardPendingTransactions() {
    final ArrayList<PublishedTransaction> toDiscard;
    synchronized (transactionLock) {
      pendingFrameStarted = false;
      pendingFrameInvalidated = false;
      if (pendingRasterTransactions.isEmpty()) {
        return;
      }
      toDiscard = new ArrayList<>(pendingRasterTransactions);
      pendingRasterTransactions.clear();
    }
    discardRasterTransactions(toDiscard);
  }

  /** Allocates a transaction so tests can spy on the instance retained by the controller. */
  @VisibleForTesting
  @RequiresApi(API_LEVELS.API_34)
  SurfaceControl.Transaction newTransaction() {
    return new SurfaceControl.Transaction();
  }

  // Called from the raster thread (or UI thread) through FlutterJNI.
  @RequiresApi(API_LEVELS.API_34)
  public FlutterOverlaySurface createOverlaySurface(int width, int height) {
    synchronized (overlayLock) {
      if (overlayerSurface == null) {
        final SurfaceControl.Builder surfaceControlBuilder = new SurfaceControl.Builder();
        surfaceControlBuilder.setBufferSize(Math.max(1, width), Math.max(1, height));
        surfaceControlBuilder.setFormat(PixelFormat.RGBA_8888);
        surfaceControlBuilder.setName("Flutter Overlay Surface");
        surfaceControlBuilder.setOpaque(false);
        surfaceControlBuilder.setHidden(false);
        final SurfaceControl surfaceControl = surfaceControlBuilder.build();
        try {
          overlayerSurface = new Surface(surfaceControl);
        } catch (RuntimeException | Error e) {
          surfaceControl.release();
          throw e;
        }
        overlaySurfaceControl = surfaceControl;
        overlaySurfaceNeedsReparent = true;
      }

      return new FlutterOverlaySurface(0, overlayerSurface);
    }
  }

  public void destroyOverlaySurface() {
    final Surface surfaceToRelease;
    final SurfaceControl surfaceControlToRelease;
    synchronized (overlayLock) {
      surfaceToRelease = overlayerSurface;
      surfaceControlToRelease = overlaySurfaceControl;
      overlayerSurface = null;
      overlaySurfaceControl = null;
      overlaySurfaceNeedsReparent = false;
      overlaySurfaceNeedsVisibilitySync = false;
      overlaySurfaceVisible = null;
    }
    syncPendingOverlayState();
    if (surfaceToRelease != null) {
      surfaceToRelease.release();
    }
    if (surfaceControlToRelease != null && Build.VERSION.SDK_INT >= API_LEVELS.API_34) {
      releaseOverlaySurfaceControl(surfaceControlToRelease);
    }
  }

  @RequiresApi(API_LEVELS.API_34)
  private void releaseOverlaySurfaceControl(@NonNull SurfaceControl surfaceControl) {
    final AttachedSurfaceControl rootSurfaceControl =
        flutterView == null ? null : flutterView.getRootSurfaceControl();
    if (rootSurfaceControl != null) {
      // Enqueue the unparent on ViewRootImpl's pending draw transaction so it stays ordered after
      // any not-yet-drawn reparent submitted via applyTransactionOnDraw().
      try (SurfaceControl.Transaction drawTx = new SurfaceControl.Transaction()) {
        if (rootSurfaceControl.applyTransactionOnDraw(drawTx.reparent(surfaceControl, null))) {
          flutterView.invalidate();
        }
      }
    }
    // Also apply an immediate unparent so an already-parented overlay is detached promptly even
    // when no further draw traversal runs (e.g. while stopped or detaching).
    try (SurfaceControl.Transaction immediateTx = new SurfaceControl.Transaction()) {
      immediateTx.reparent(surfaceControl, null).apply();
    }
    surfaceControl.release();
  }

  @RequiresApi(API_LEVELS.API_34)
  public void showOverlaySurface() {
    flushCompletedTraversalIfNeeded();
    if (isDeferringFrame()) {
      ensureFrameInProgress("showOverlaySurface()");
      pendingViewOps.add(this::applyShowOverlaySurface);
      return;
    }
    applyShowOverlaySurface();
  }

  @RequiresApi(API_LEVELS.API_34)
  private void applyShowOverlaySurface() {
    synchronized (overlayLock) {
      if (overlaySurfaceControl == null) {
        return;
      }
      SurfaceControl.Transaction tx = platformTransaction();
      overlaySurfaceVisible = Boolean.TRUE;
      overlaySurfaceNeedsVisibilitySync = false;
      tx.setVisibility(overlaySurfaceControl, /* visible= */ true);
    }
  }

  // Must be called while holding overlayLock.
  @RequiresApi(API_LEVELS.API_34)
  @NonNull
  private SurfaceControl.Transaction reparentOverlaySurfaceIfNeeded(
      @NonNull SurfaceControl.Transaction tx, @NonNull AttachedSurfaceControl rootSurfaceControl) {
    if (!overlaySurfaceNeedsReparent || overlaySurfaceControl == null) {
      return tx;
    }
    try (SurfaceControl.Transaction reparentTx =
        rootSurfaceControl.buildReparentTransaction(overlaySurfaceControl)) {
      if (reparentTx != null) {
        reparentTx.setLayer(overlaySurfaceControl, 1000);
        tx = tx.merge(reparentTx);
        overlaySurfaceNeedsReparent = false;
      }
    }
    return tx;
  }

  @RequiresApi(API_LEVELS.API_34)
  public void hideOverlaySurface() {
    flushCompletedTraversalIfNeeded();
    if (isDeferringFrame()) {
      ensureFrameInProgress("hideOverlaySurface()");
      pendingViewOps.add(this::applyHideOverlaySurface);
      return;
    }
    applyHideOverlaySurface();
  }

  @RequiresApi(API_LEVELS.API_34)
  private void applyHideOverlaySurface() {
    synchronized (overlayLock) {
      if (overlaySurfaceControl == null) {
        return;
      }
      SurfaceControl.Transaction tx = platformTransaction();
      overlaySurfaceVisible = Boolean.FALSE;
      overlaySurfaceNeedsVisibilitySync = false;
      tx.setVisibility(overlaySurfaceControl, /* visible= */ false);
    }
  }

  public boolean isHcppEnabled() {
    if (flutterJNI == null) {
      return false;
    }
    return flutterJNI.IsSurfaceControlEnabled();
  }

  //// Message Handler ///////

  final PlatformViewsChannel2.PlatformViewsHandler channelHandler =
      new PlatformViewsChannel2.PlatformViewsHandler() {

        @Override
        public void createPlatformView(@NonNull PlatformViewCreationRequest request) {
          createFlutterPlatformView(request);
        }

        @Override
        public void dispose(int viewId) {
          final PendingSurfaceClip pendingClip = pendingSurfaceClips.get(viewId);
          if (pendingClip != null) {
            pendingSurfaceClips.remove(viewId);
            pendingClip.removeCallback();
          }
          final PlatformView platformView = platformViews.get(viewId);
          if (platformView == null) {
            Log.e(TAG, "Disposing unknown platform view with id: " + viewId);
            return;
          }
          if (platformView.getView() != null) {
            final View embeddedView = platformView.getView();
            final ViewGroup pvParent = (ViewGroup) embeddedView.getParent();
            if (pvParent != null) {
              // Eagerly remove the embedded view from the PlatformViewWrapper.
              // Without this call, we see some crashes because removing the view
              // is used as a signal to stop processing.
              pvParent.removeView(embeddedView);
            }
          }
          platformViews.remove(viewId);
          try {
            platformView.dispose();
          } catch (RuntimeException exception) {
            Log.e(TAG, "Disposing platform view threw an exception", exception);
          }

          // The platform view is displayed using a PlatformViewLayer.
          final FlutterMutatorView parentView = platformViewParent.get(viewId);
          if (parentView != null) {
            parentView.removeAllViews();
            parentView.unsetOnDescendantFocusChangeListener();

            final ViewGroup mutatorViewParent = (ViewGroup) parentView.getParent();
            if (mutatorViewParent != null) {
              mutatorViewParent.removeView(parentView);
            }
            platformViewParent.remove(viewId);
          }
        }

        @Override
        public void onTouch(@NonNull PlatformViewTouch touch) {
          final int viewId = touch.viewId;
          final float density = context.getResources().getDisplayMetrics().density;

          final PlatformView platformView = platformViews.get(viewId);
          if (platformView == null) {
            Log.e(TAG, "Sending touch to an unknown view with id: " + viewId);
            return;
          }
          final View view = platformView.getView();
          if (view == null) {
            Log.e(TAG, "Sending touch to a null view with id: " + viewId);
            return;
          }
          final MotionEvent event = toMotionEvent(density, touch);
          view.dispatchTouchEvent(event);
        }

        @Override
        public void setDirection(int viewId, int direction) {
          final PlatformView platformView = platformViews.get(viewId);
          if (platformView == null) {
            Log.e(TAG, "Setting direction to an unknown view with id: " + viewId);
            return;
          }
          View embeddedView = platformView.getView();
          if (embeddedView == null) {
            Log.e(TAG, "Setting direction to a null view with id: " + viewId);
            return;
          }
          embeddedView.setLayoutDirection(direction);
        }

        @Override
        public void clearFocus(int viewId) {
          final PlatformView platformView = platformViews.get(viewId);
          if (platformView == null) {
            Log.e(TAG, "Clearing focus on an unknown view with id: " + viewId);
            return;
          }
          View embeddedView = platformView.getView();
          if (embeddedView == null) {
            Log.e(TAG, "Clearing focus on a null view with id: " + viewId);
            return;
          }
          embeddedView.clearFocus();
        }

        @Override
        public void onRejectGesture(int viewId, long gestureId) {
          final MotionEvent event =
              motionEventTracker.peek(MotionEventTracker.MotionEventId.from(gestureId));
          if (event == null) {
            return;
          }
          final FlutterMutatorView parentView = platformViewParent.get(viewId);
          if (parentView != null) {
            parentView.onFlutterWonGesture(event.getDownTime());
          }
        }

        @Override
        public boolean isSurfaceControlEnabled() {
          return isHcppEnabled();
        }
      };
}
