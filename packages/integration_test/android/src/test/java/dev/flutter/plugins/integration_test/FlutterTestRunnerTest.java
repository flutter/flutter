// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package dev.flutter.plugins.integration_test;

import static org.junit.Assert.assertEquals;
import static org.mockito.Mockito.mock;

import android.app.Activity;
import androidx.test.rule.ActivityTestRule;
import com.google.common.util.concurrent.SettableFuture;
import java.lang.reflect.Field;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.junit.Rule;
import org.junit.Test;
import org.junit.runner.Description;
import org.junit.runner.notification.Failure;
import org.junit.runner.notification.RunListener;
import org.junit.runner.notification.RunNotifier;

public class FlutterTestRunnerTest {

  /**
   * A test class with an {@link ActivityTestRule} {@code @Rule}, as required by
   * {@link FlutterTestRunner}.
   */
  public static class FakeTestClass {
    @Rule
    @SuppressWarnings("unchecked")
    public final ActivityTestRule<Activity> rule =
        (ActivityTestRule<Activity>) mock(ActivityTestRule.class);
  }

  private static class RecordingRunListener extends RunListener {
    final List<Description> runStartedDescriptions = new ArrayList<>();
    final List<Description> startedDescriptions = new ArrayList<>();
    final List<Failure> failures = new ArrayList<>();

    @Override
    public void testRunStarted(Description description) {
      runStartedDescriptions.add(description);
    }

    @Override
    public void testStarted(Description description) {
      startedDescriptions.add(description);
    }

    @Override
    public void testFailure(Failure failure) {
      failures.add(failure);
    }
  }

  private static void setTestResults(Map<String, String> results) throws Exception {
    Field field = IntegrationTestPlugin.class.getDeclaredField("testResultsSettable");
    field.setAccessible(true);
    @SuppressWarnings("unchecked")
    SettableFuture<Map<String, String>> future =
        (SettableFuture<Map<String, String>>) field.get(null);
    future.set(results);
  }

  @Test
  public void runFiresTestRunStartedWithSuiteMatchingReportedTests() throws Exception {
    Map<String, String> dartResults = new LinkedHashMap<>();
    dartResults.put("test one", "success");
    dartResults.put("test two", "failure details");
    dartResults.put("test three", "success");
    setTestResults(dartResults);

    RunNotifier notifier = new RunNotifier();
    RecordingRunListener listener = new RecordingRunListener();
    notifier.addListener(listener);

    new FlutterTestRunner(FakeTestClass.class).run(notifier);

    // The runner must re-report the run with a suite description whose test
    // count matches the number of Dart tests, so that instrumentation
    // listeners derive the correct numtests expected count before any test
    // status is sent.
    assertEquals(1, listener.runStartedDescriptions.size());
    Description suite = listener.runStartedDescriptions.get(0);
    assertEquals(FakeTestClass.class, suite.getTestClass());
    assertEquals(3, suite.testCount());

    assertEquals(3, listener.startedDescriptions.size());
    List<String> reportedNames = new ArrayList<>();
    for (Description description : listener.startedDescriptions) {
      reportedNames.add(description.getMethodName());
    }
    assertEquals(Arrays.asList("test one", "test two", "test three"), reportedNames);

    assertEquals(1, listener.failures.size());
    assertEquals("test two", listener.failures.get(0).getDescription().getMethodName());
  }
}
