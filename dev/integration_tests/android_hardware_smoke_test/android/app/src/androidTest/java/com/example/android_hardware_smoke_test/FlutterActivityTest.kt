// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@file:Suppress("PackageName")

package com.example.android_hardware_smoke_test

import android.app.ActivityManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ColorSpace
import android.graphics.Rect
import android.os.Build
import android.os.Process
import android.util.Base64
import android.util.Log
import androidx.lifecycle.Lifecycle
import androidx.test.ext.junit.rules.ActivityScenarioRule
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import org.junit.AfterClass
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayOutputStream
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

private class BlankScreenshotException(
    message: String
) : IllegalStateException(message)

private class EglInitializationException(
    message: String
) : IllegalStateException(message)

@RunWith(AndroidJUnit4::class)
class FlutterActivityTest {
    companion object {
        private const val TAG = "FlutterActivityTest"
        private const val SCREENSHOT_CAPTURE_DELAY_MS = 200L
        private const val DIAGNOSTIC_WARNING_DELAY_SEC = 5L
        private const val TEST_TIMEOUT_SEC = 60L
        private const val TEARDOWN_CYCLES = 5
        private const val TEARDOWN_RENDER_TIMEOUT_SEC = 30L
        private const val TEARDOWN_DESTROY_TIMEOUT_SEC = 15L
        private const val TEARDOWN_PROCESS_SUFFIX = ":engine_teardown"

        // Keep in sync with _firstFatalGraphicsLogcatError in run_android_hardware_smoke_tests.dart.
        private val FATAL_GRAPHICS_ERROR_PATTERNS =
            listOf(
                "EGL_NOT_INITIALIZED",
                "EGL_BAD_ALLOC",
                "EGL_BAD_CONFIG",
                "EGL_BAD_CONTEXT",
                "EGL_BAD_DISPLAY",
                "EGL_BAD_NATIVE_WINDOW",
                "EGL_BAD_SURFACE",
                "EGL_CONTEXT_LOST",
                "Failed to create EGLSurface",
                "Failed to initialize EGL",
                "Unable to initialize EGL",
                "Failed to establish connection with the host",
                "vulkan: Failed to get host connection",
                "Could not create Vulkan instance",
                "Could not create surface from invalid Android context"
            )

        @JvmStatic
        @AfterClass
        fun tearDownClass() {
            InstrumentationRegistry.getInstrumentation().runOnMainSync {
                MainActivity.evictEngineCache()
            }
        }

        private fun verifyNoGraphicsPipelineErrors(marker: String) {
            val errors = getGraphicsPipelineErrors(marker)
            if (errors.isNotEmpty()) {
                InstrumentationRegistry.getInstrumentation().runOnMainSync {
                    MainActivity.evictEngineCache()
                }
                throw EglInitializationException(
                    "Graphics pipeline/EGL failure detected in process logcat:\n${errors.joinToString("\n")}"
                )
            }
        }

        private fun hasGraphicsPipelineErrors(marker: String): Boolean = getGraphicsPipelineErrors(marker).isNotEmpty()

        private fun isFatalGraphicsPipelineError(line: String): Boolean {
            if (line.contains("eglInitialize(") && line.contains(") failed (")) {
                return true
            }
            // Android HWUI logs EGL_SWAP_BEHAVIOR_PRESERVED and 101010-2 'error = EGL_SUCCESS' probe
            // warnings unconditionally during normal startup on SwiftShader and headless emulators.
            if (line.contains("EGL_SWAP_BEHAVIOR_PRESERVED") || line.contains("error = EGL_SUCCESS")) {
                return false
            }
            return FATAL_GRAPHICS_ERROR_PATTERNS.any { pattern -> line.contains(pattern) }
        }

        private fun getGraphicsPipelineErrors(marker: String): List<String> {
            try {
                val pid = android.os.Process.myPid()
                val instrumentation = InstrumentationRegistry.getInstrumentation()
                // Include $TAG:I alongside *:W so the Log.i(TAG, marker) boundary line is present
                // in the dump, and filter for explicit fatal errors because Android's HWUI
                // RenderThread runs inside this PID and emits benign warnings (such as Davey!
                // slow-frame logs and capability probes) that would otherwise preempt
                // BlankScreenshotException retries.
                val pfd = instrumentation.uiAutomation.executeShellCommand("logcat -d --pid=$pid $TAG:I *:W")
                return android.os.ParcelFileDescriptor.AutoCloseInputStream(pfd).bufferedReader().useLines { lines ->
                    lines
                        .dropWhile { line -> !line.contains(marker) }
                        .filter(::isFatalGraphicsPipelineError)
                        .toList()
                }
            } catch (e: Exception) {
                Log.w(TAG, "Failed to self-inspect logcat: ${e.message}")
                return emptyList()
            }
        }

        private fun isBitmapBlank(bitmap: Bitmap): Boolean {
            val width = bitmap.width
            val height = bitmap.height
            val pixels = IntArray(width * height)
            bitmap.getPixels(pixels, 0, width, 0, 0, width, height)
            val firstPixel = pixels[0]
            if (firstPixel != android.graphics.Color.TRANSPARENT && firstPixel != android.graphics.Color.BLACK) {
                return false
            }
            for (pixel in pixels) {
                if (pixel != firstPixel) {
                    return false
                }
            }
            return true
        }
    }

    @get:Rule val rule = ActivityScenarioRule(MainActivity::class.java)

    /**
     * Common test body for executing a test on the device by sending a command to the Flutter
     * application.
     *
     * Sends a JSON message over the [BasicMessageChannel] containing the [testName] and an
     * on-device comparison request instruction. The test awaits a completed frame render reply up
     * to 60 seconds, logging warning diagnostics if the operation is exceptionally slow.
     *
     * @param testName The descriptive identifier of the test case to render and compare.
     */
    private fun templateTest(testName: String) {
        val maxAttempts = 3
        var lastException: Throwable? = null

        for (currentAttempt in 1..maxAttempts) {
            val marker = "START_${testName}_attempt${currentAttempt}_${System.currentTimeMillis()}"
            Log.i(TAG, marker)
            Log.d(TAG, "Starting $testName (attempt $currentAttempt/$maxAttempts)")

            try {
                runAttempt(testName, marker)
                return
            } catch (e: Throwable) {
                lastException = e
                Log.w(TAG, "Attempt $currentAttempt failed: ${e.message}")

                if (e is org.junit.AssumptionViolatedException) {
                    throw e
                }
                // Only BlankScreenshotException is retried via Activity recreation. Process-level
                // EglInitializationException cannot be recovered via Activity recreation and must
                // fail immediately, while golden mismatches and assertion errors must also fail on
                // attempt 1 so real rendering regressions are not masked.
                if (!isBlankScreenshotException(e)) {
                    throw RuntimeException(
                        "Test '$testName' failed on attempt $currentAttempt with a non-retryable error: ${e.message}",
                        e
                    )
                }

                if (currentAttempt < maxAttempts) {
                    Log.i(TAG, "Recreating activity for next attempt...")
                    rule.scenario.recreate()
                }
            }
        }

        throw RuntimeException(
            "Test '$testName' failed to capture a valid screenshot after $maxAttempts attempts.",
            lastException
        )
    }

    private fun isBlankScreenshotException(e: Throwable?): Boolean {
        if (e == null) return false
        if (e is BlankScreenshotException) return true
        return isBlankScreenshotException(e.cause)
    }

    private fun runAttempt(
        testName: String,
        marker: String
    ) {
        val future = CompletableFuture<String>()
        rule.scenario.onActivity { activity ->
            // Confirm screen is not locked by checking activity has lifecycle state RESUMED
            assertEquals(Lifecycle.State.RESUMED, activity.lifecycle.currentState)
            try {
                val isPlatformView = testName.startsWith(Constants.PLATFORM_VIEW_PREFIX)
                val message =
                    JSONObject().apply {
                        put(Constants.KEY_TEST_NAME, testName)
                        put(Constants.KEY_PERFORM_APP_SIDE_GOLDEN_COMPARE, !isPlatformView)
                    }

                Log.d(TAG, "Sending '$message' on message channel")
                activity.messageChannel?.send(message) { reply ->
                    try {
                        val replyJson =
                            reply as? JSONObject
                                ?: throw IllegalStateException("Expected JSONObject reply from Dart, but received: $reply")
                        val replyMessage = replyJson.getString(Constants.KEY_MESSAGE)

                        if (replyMessage == "Skipped") {
                            val reason = replyJson.optString(Constants.KEY_REASON, "Unsupported")
                            future.complete("Skipped: $reason")
                        } else if (isPlatformView && replyMessage.startsWith("Rendered ${Constants.PLATFORM_VIEW_PREFIX}")) {
                            val x = replyJson.getInt(Constants.KEY_X)
                            val y = replyJson.getInt(Constants.KEY_Y)
                            val width = replyJson.getInt(Constants.KEY_WIDTH)
                            val height = replyJson.getInt(Constants.KEY_HEIGHT)

                            captureAndSendScreenshot(x, y, width, height, testName, marker, future)
                        } else {
                            future.complete(replyMessage)
                        }
                    } catch (e: Exception) {
                        future.completeExceptionally(e)
                    }
                }
            } catch (e: Exception) {
                future.completeExceptionally(e)
            }
        }

        // Schedule a diagnostic warning log if the rendering is exceptionally slow
        val executor = Executors.newSingleThreadScheduledExecutor()
        executor.schedule(
            {
                if (!future.isDone) {
                    Log.w(
                        TAG,
                        "Rendering '$testName' is taking longer than expected (exceeded $DIAGNOSTIC_WARNING_DELAY_SEC seconds)..."
                    )
                }
            },
            DIAGNOSTIC_WARNING_DELAY_SEC,
            TimeUnit.SECONDS
        )

        val reply: String
        try {
            // Wait with a very generous timeout to catch true deadlocks/crashes
            reply = future.get(TEST_TIMEOUT_SEC, TimeUnit.SECONDS)
        } catch (e: Exception) {
            Log.e(TAG, "$testName Failed to receive result on message channel: ${e.message}")
            throw RuntimeException(e)
        } finally {
            executor.shutdown()
        }

        Log.d(TAG, "Received $reply on message channel")
        if (reply.startsWith("Skipped")) {
            Log.w(TAG, "$testName: Skipped - $reply")
            org.junit.Assume.assumeTrue(reply, false)
            return
        }

        if (testName.startsWith(Constants.PLATFORM_VIEW_PREFIX)) {
            assertEquals("Comparison Success", reply)
        } else {
            assertEquals("Rendered $testName", reply)
        }
    }

    /**
     * Returns the [bounds] region of this bitmap in sRGB. The goldens are sRGB, but wide-gamut
     * devices can return Display P3 screenshots. Never recycles this bitmap, and may return it
     * unchanged.
     */
    private fun Bitmap.cropToSrgb(bounds: Rect): Bitmap {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || colorSpace?.isSrgb != false) {
            return Bitmap.createBitmap(this, bounds.left, bounds.top, bounds.width(), bounds.height())
        }
        val cropped =
            Bitmap.createBitmap(
                bounds.width(),
                bounds.height(),
                Bitmap.Config.ARGB_8888,
                hasAlpha(),
                ColorSpace.get(ColorSpace.Named.SRGB)
            )
        // Drawing into an sRGB bitmap converts the colors.
        Canvas(cropped).drawBitmap(this, bounds, Rect(0, 0, bounds.width(), bounds.height()), null)
        return cropped
    }

    private fun captureAndSendScreenshot(
        x: Int,
        y: Int,
        width: Int,
        height: Int,
        testName: String,
        marker: String,
        future: CompletableFuture<String>
    ) {
        if (x < 0 || y < 0 || width <= 0 || height <= 0) {
            throw IllegalArgumentException("Invalid crop bounds: x=$x, y=$y, width=$width, height=$height")
        }

        // Capture the screenshot on a background thread with a short delay. We must NOT sleep or capture
        // on the Main UI Thread to avoid blocking frame rendering or causing an ANR.
        val screenshotExecutor = Executors.newSingleThreadScheduledExecutor()
        screenshotExecutor.schedule({
            try {
                // Capture the true screen output using UiAutomation from this privileged instrumentation runner process.
                val instrumentation = InstrumentationRegistry.getInstrumentation()
                var cropped: Bitmap? = null
                val maxAttempts = 3

                for (attempt in 1..maxAttempts) {
                    val screenshot = instrumentation.uiAutomation.takeScreenshot()
                    if (screenshot == null) {
                        Log.w(TAG, "UiAutomation.takeScreenshot() returned null (attempt $attempt/$maxAttempts)")
                    } else {
                        if (x + width > screenshot.width || y + height > screenshot.height) {
                            screenshot.recycle()
                            throw IllegalArgumentException(
                                "Crop bounds out of screen range: x=$x, y=$y, width=$width, height=$height, screenshot.width=${screenshot.width}, screenshot.height=${screenshot.height}"
                            )
                        }

                        // Crop the full-screen screenshot to the exact widget bounds.
                        val candidate = screenshot.cropToSrgb(Rect(x, y, x + width, y + height))
                        if (candidate != screenshot) {
                            screenshot.recycle()
                        }

                        if (!isBitmapBlank(candidate)) {
                            cropped = candidate
                            break
                        }

                        Log.w(TAG, "Captured screenshot is blank/empty (attempt $attempt/$maxAttempts)")
                        candidate.recycle()
                    }

                    // If the graphics pipeline has failed, further screenshot retries in this process
                    // are futile. Break early so verifyNoGraphicsPipelineErrors aborts immediately.
                    if (hasGraphicsPipelineErrors(marker)) {
                        Log.w(TAG, "Graphics pipeline/EGL error detected during screenshot. Short-circuiting retries.")
                        break
                    }

                    if (attempt < maxAttempts) {
                        Thread.sleep(200)
                    }
                }

                // Verify logcat first to prioritize EGL diagnostics over generic blank screenshot errors.
                verifyNoGraphicsPipelineErrors(marker)

                if (cropped == null) {
                    // Evict engine cache if a screenshot is blank but no logcat EGL error was detected,
                    // ensuring any subsequent test run attempt starts with a clean engine instance.
                    InstrumentationRegistry.getInstrumentation().runOnMainSync {
                        MainActivity.evictEngineCache()
                    }
                    throw BlankScreenshotException(
                        "Captured screenshot is blank/empty after $maxAttempts attempts."
                    )
                }

                val stream = ByteArrayOutputStream()
                try {
                    cropped.compress(Bitmap.CompressFormat.PNG, 100, stream)
                } finally {
                    cropped.recycle()
                }
                val croppedBytes = stream.toByteArray()
                val base64Image = Base64.encodeToString(croppedBytes, Base64.NO_WRAP)

                val compareMsg =
                    JSONObject().apply {
                        put(Constants.KEY_COMMAND, Constants.COMMAND_COMPARE_GOLDEN)
                        put(Constants.KEY_TEST_NAME, testName)
                        put(Constants.KEY_IMAGE_BYTES, base64Image)
                    }

                Log.d(TAG, "Sending compare_golden request to Dart app")
                // Send the cropped PNG bytes back to Dart so all golden comparisons are resolved via Dart's matchesGoldenFile.
                rule.scenario.onActivity { mainActivity ->
                    mainActivity.messageChannel?.send(compareMsg) { compareReply ->
                        try {
                            val compareReplyJson =
                                compareReply as? JSONObject
                                    ?: throw IllegalStateException(
                                        "Expected JSONObject reply from compare_golden request, but received: $compareReply"
                                    )
                            future.complete(compareReplyJson.getString(Constants.KEY_MESSAGE))
                        } catch (e: Exception) {
                            future.completeExceptionally(e)
                        }
                    }
                }
            } catch (e: Exception) {
                future.completeExceptionally(e)
            } finally {
                screenshotExecutor.shutdown()
            }
        }, SCREENSHOT_CAPTURE_DELAY_MS, TimeUnit.MILLISECONDS)
    }

    @Test
    fun blueRectangleTest() {
        templateTest(Constants.BLUE_RECTANGLE_TEST)
    }

    @Test
    fun trianglePathTest() {
        templateTest(Constants.TRIANGLE_PATH_TEST)
    }

    @Test
    fun textTest() {
        templateTest(Constants.TEXT_TEST)
    }

    @Test
    fun imageTest() {
        templateTest(Constants.IMAGE_TEST)
    }

    @Test
    fun advancedBlendTest() {
        templateTest(Constants.ADVANCED_BLEND_TEST)
    }

    @Test
    fun backdropFilterBlurTest() {
        templateTest(Constants.BACKDROP_FILTER_BLUR_TEST)
    }

    @Test
    fun platformViewTextureLayerTest() {
        templateTest(Constants.PLATFORM_VIEW_TEXTURE_LAYER_TEST)
    }

    @Test
    fun platformViewHybridCompositionTest() {
        templateTest(Constants.PLATFORM_VIEW_HYBRID_COMPOSITION_TEST)
    }

    @Test
    fun platformViewHybridCompositionPlusPlusTest() {
        templateTest(Constants.PLATFORM_VIEW_HYBRID_COMPOSITION_PLUS_PLUS_TEST)
    }

    private class TeardownCycleFutures {
        val rendered = CompletableFuture<String?>()
        val destroying = CompletableFuture<Unit>()
        val destroyed = CompletableFuture<Unit>()
    }

    private fun registerTeardownReceiver(
        context: Context,
        expectedCycle: AtomicInteger,
        currentFutures: AtomicReference<TeardownCycleFutures?>
    ): BroadcastReceiver {
        val receiver =
            object : BroadcastReceiver() {
                override fun onReceive(
                    receiverContext: Context,
                    intent: Intent
                ) {
                    val cycle = intent.getIntExtra(EngineTeardownActivity.EXTRA_CYCLE, -1)
                    if (cycle != expectedCycle.get()) {
                        return
                    }
                    val futures = currentFutures.get() ?: return
                    when (intent.action) {
                        EngineTeardownActivity.ACTION_RENDERED ->
                            futures.rendered.complete(intent.getStringExtra(EngineTeardownActivity.EXTRA_ERROR))
                        EngineTeardownActivity.ACTION_DESTROYING -> futures.destroying.complete(Unit)
                        EngineTeardownActivity.ACTION_DESTROYED -> futures.destroyed.complete(Unit)
                    }
                }
            }
        val filter =
            IntentFilter().apply {
                addAction(EngineTeardownActivity.ACTION_RENDERED)
                addAction(EngineTeardownActivity.ACTION_DESTROYING)
                addAction(EngineTeardownActivity.ACTION_DESTROYED)
            }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(receiver, filter)
        }
        return receiver
    }

    private fun killTeardownProcess(context: Context) {
        val activityManager = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val targetProcess = "${context.packageName}$TEARDOWN_PROCESS_SUFFIX"
        activityManager
            ?.runningAppProcesses
            ?.filter { it.processName == targetProcess }
            ?.forEach { proc ->
                Log.i(TAG, "Killing lingering $targetProcess process (pid=${proc.pid})")
                Process.killProcess(proc.pid)
            }
    }

    private fun runTeardownCycle(
        context: Context,
        cycle: Int,
        cycles: Int,
        futures: TeardownCycleFutures
    ) {
        Log.i(TAG, "engineTeardownTest cycle $cycle/$cycles: launching EngineTeardownActivity")
        val launchIntent =
            Intent(context, EngineTeardownActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
                putExtra(EngineTeardownActivity.EXTRA_CYCLE, cycle)
            }
        context.startActivity(launchIntent)

        val renderError =
            try {
                futures.rendered.get(TEARDOWN_RENDER_TIMEOUT_SEC, TimeUnit.SECONDS)
            } catch (e: TimeoutException) {
                throw AssertionError(
                    "engineTeardownTest cycle $cycle/$cycles timed out after " +
                        "${TEARDOWN_RENDER_TIMEOUT_SEC}s waiting for initial frame render.",
                    e
                )
            }
        if (renderError != null) {
            throw AssertionError("engineTeardownTest cycle $cycle failed to render: $renderError")
        }

        try {
            futures.destroying.get(TEARDOWN_DESTROY_TIMEOUT_SEC, TimeUnit.SECONDS)
        } catch (e: TimeoutException) {
            throw AssertionError(
                "engineTeardownTest cycle $cycle/$cycles timed out after " +
                    "${TEARDOWN_DESTROY_TIMEOUT_SEC}s waiting for EngineTeardownActivity.onDestroy() to begin.",
                e
            )
        }

        try {
            futures.destroyed.get(TEARDOWN_DESTROY_TIMEOUT_SEC, TimeUnit.SECONDS)
        } catch (e: TimeoutException) {
            throw AssertionError(
                "engineTeardownTest cycle $cycle/$cycles timed out after " +
                    "${TEARDOWN_DESTROY_TIMEOUT_SEC}s waiting for FlutterEngine teardown (possible vkDestroyDevice hang).",
                e
            )
        }
    }

    @Test
    fun engineTeardownTest() {
        val targetContext = InstrumentationRegistry.getInstrumentation().targetContext

        // Close the rule-managed MainActivity so the isolated :engine_teardown
        // activity owns the screen during the stress loop.
        rule.scenario.close()

        val expectedCycle = AtomicInteger(0)
        val currentFutures = AtomicReference<TeardownCycleFutures?>(null)
        val receiver = registerTeardownReceiver(targetContext, expectedCycle, currentFutures)

        try {
            for (cycle in 1..TEARDOWN_CYCLES) {
                val futures = TeardownCycleFutures()
                currentFutures.set(futures)
                expectedCycle.set(cycle)
                runTeardownCycle(targetContext, cycle, TEARDOWN_CYCLES, futures)
            }
        } finally {
            currentFutures.set(null)
            targetContext.unregisterReceiver(receiver)
            killTeardownProcess(targetContext)
        }
    }
}
