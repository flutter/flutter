// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.engine.systemchannels;

import static io.flutter.Build.API_LEVELS;
import static junit.framework.TestCase.assertEquals;
import static junit.framework.TestCase.assertFalse;
import static junit.framework.TestCase.assertTrue;
import static org.mockito.Mockito.eq;
import static org.mockito.Mockito.isNull;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;

import android.annotation.TargetApi;
import android.util.DisplayMetrics;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.flutter.embedding.engine.dart.DartExecutor;
import io.flutter.embedding.engine.systemchannels.SettingsChannel.ConfigurationQueue.SentConfiguration;
import io.flutter.plugin.common.BasicMessageChannel;
import io.flutter.plugin.common.JSONMessageCodec;
import java.nio.ByteBuffer;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.robolectric.annotation.Config;

@RunWith(AndroidJUnit4.class)
public class SettingsChannelTest {
  @Test
  @TargetApi(API_LEVELS.API_33)
  @Config(sdk = API_LEVELS.API_33)
  @SuppressWarnings("deprecation")
  // DartExecutor.send is deprecated.
  public void setDisplayMetricsDoesNothingOnAPILevel33() {
    final DartExecutor executor = mock(DartExecutor.class);
    executor.onAttachedToJNI();
    final SettingsChannel settingsChannel = new SettingsChannel(executor);

    final ArgumentCaptor<ByteBuffer> messageCaptor = ArgumentCaptor.forClass(ByteBuffer.class);

    settingsChannel.startMessage().setDisplayMetrics(mock(DisplayMetrics.class)).send();

    verify(executor).send(eq("flutter/settings"), messageCaptor.capture(), isNull());
  }

  @Test
  @TargetApi(API_LEVELS.API_34)
  @Config(minSdk = API_LEVELS.API_34)
  public void twoDifferentSettingsChannelDoNotShareState() {
    final DartExecutor executor = mock(DartExecutor.class);
    executor.onAttachedToJNI();
    final SettingsChannel settingsChannel1 = new SettingsChannel(executor);
    final SettingsChannel settingsChannel2 = new SettingsChannel(executor);

    DisplayMetrics metrics1 = mock(DisplayMetrics.class);
    DisplayMetrics metrics2 = mock(DisplayMetrics.class);

    settingsChannel1.startMessage().setTextScaleFactor(1.0f).setDisplayMetrics(metrics1).send();
    settingsChannel2.startMessage().setTextScaleFactor(2.0f).setDisplayMetrics(metrics2).send();

    int configId1 = settingsChannel1.configurationQueue.sentQueue.peek().generationNumber;
    int configId2 = settingsChannel2.configurationQueue.sentQueue.peek().generationNumber;

    assertEquals(metrics1, settingsChannel1.getPastDisplayMetrics(configId1));
    assertEquals(metrics2, settingsChannel2.getPastDisplayMetrics(configId2));
  }

  @Test
  public void configurationQueueWorks() {
    final SettingsChannel.ConfigurationQueue queue = new SettingsChannel.ConfigurationQueue();

    SentConfiguration config1 = new SentConfiguration(mock(DisplayMetrics.class));
    SentConfiguration config2 = new SentConfiguration(mock(DisplayMetrics.class));

    queue.enqueueConfiguration(config1);
    queue.enqueueConfiguration(config2);

    assertEquals(
        config1.generationNumber,
        queue.getConfiguration(config1.generationNumber).generationNumber);
    // Can get the same configuration more than once.
    assertEquals(
        config2.generationNumber,
        queue.getConfiguration(config2.generationNumber).generationNumber);
    assertEquals(
        config2.generationNumber,
        queue.getConfiguration(config2.generationNumber).generationNumber);

    SentConfiguration config3 = new SentConfiguration(mock(DisplayMetrics.class));
    SentConfiguration config4 = new SentConfiguration(mock(DisplayMetrics.class));

    queue.enqueueConfiguration(config3);
    queue.enqueueConfiguration(config4);

    assertEquals(
        config4.generationNumber,
        queue.getConfiguration(config4.generationNumber).generationNumber);
    // Can get the same configuration more than once.
    assertEquals(
        config4.generationNumber,
        queue.getConfiguration(config4.generationNumber).generationNumber);

    final BasicMessageChannel.Reply replyFor5 =
        queue.enqueueConfiguration(new SentConfiguration(mock(DisplayMetrics.class)));
    final SentConfiguration config6 = new SentConfiguration(mock(DisplayMetrics.class));
    final BasicMessageChannel.Reply replyFor6 = queue.enqueueConfiguration(config6);
    replyFor5.reply(null);
    replyFor6.reply(null);
    assertEquals(
        config6.generationNumber,
        queue.getConfiguration(config6.generationNumber).generationNumber);
    assertEquals(
        config6.generationNumber,
        queue.getConfiguration(config6.generationNumber).generationNumber);
  }

  @Test
  @TargetApi(API_LEVELS.API_33)
  @Config(sdk = API_LEVELS.API_33)
  @SuppressWarnings("deprecation")
  // DartExecutor.send is deprecated.
  public void setSupportsShowingSystemContextMenu_encodesFlagInMessage() throws Exception {
    final DartExecutor executor = mock(DartExecutor.class);
    executor.onAttachedToJNI();
    final SettingsChannel settingsChannel = new SettingsChannel(executor);

    final ArgumentCaptor<ByteBuffer> messageCaptor = ArgumentCaptor.forClass(ByteBuffer.class);
    settingsChannel.startMessage().setSupportsShowingSystemContextMenu(true).send();
    verify(executor).send(eq("flutter/settings"), messageCaptor.capture(), isNull());

    final ByteBuffer trueBytes = messageCaptor.getValue();
    if (trueBytes.remaining() == 0) {
      trueBytes.rewind();
    }
    final JSONObject truePayload = (JSONObject) JSONMessageCodec.INSTANCE.decodeMessage(trueBytes);
    assertTrue(truePayload.getBoolean("supportsShowingSystemContextMenu"));

    final ArgumentCaptor<ByteBuffer> falseCaptor = ArgumentCaptor.forClass(ByteBuffer.class);
    final SettingsChannel settingsChannel2 = new SettingsChannel(executor);
    settingsChannel2.startMessage().setSupportsShowingSystemContextMenu(false).send();
    verify(executor, org.mockito.Mockito.times(2))
        .send(eq("flutter/settings"), falseCaptor.capture(), isNull());

    final ByteBuffer falseBytes = falseCaptor.getValue();
    if (falseBytes.remaining() == 0) {
      falseBytes.rewind();
    }
    final JSONObject falsePayload =
        (JSONObject) JSONMessageCodec.INSTANCE.decodeMessage(falseBytes);
    assertFalse(falsePayload.getBoolean("supportsShowingSystemContextMenu"));
  }

  // TODO(LongCatIsLooong): add tests for API 34 code path.
  // https://github.com/flutter/flutter/issues/128825
}
