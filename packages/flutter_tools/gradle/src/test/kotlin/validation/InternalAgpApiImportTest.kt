// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package com.flutter.gradle.validation

import java.io.File
import kotlin.test.Test
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

/**
 * Defense-in-depth guard for the AGP public-API boundary
 * (https://github.com/flutter/flutter/issues/180137).
 *
 * `build.gradle.kts` compiles and tests against AGP's public `com.android.tools.build:gradle-api`
 * artifact, which enforces at compile time that Kotlin/Java sources cannot reference AGP internal
 * classes. This test additionally scans `src/main` and `src/test` so that reflection strings,
 * Groovy/Gradle scripts, or an accidental revert to the full `gradle` artifact cannot reintroduce
 * references to AGP internals (`com.android.build.gradle.internal.*` or
 * `com.android.builder.internal.*`).
 */
class InternalAgpApiImportTest {
    private val internalApiPattern =
        Regex("""\bcom\.android\.build\.gradle\.internal\b|\bcom\.android\.builder\.internal\b""")

    private fun findSourceDir(relativePath: String): File {
        val workingDir = File(".")
        val dir =
            listOf(
                File(relativePath),
                File("packages/flutter_tools/gradle/$relativePath")
            ).firstOrNull { it.isDirectory }
        return assertNotNull(
            dir,
            "Expected to find $relativePath relative to test working directory (${workingDir.absolutePath})."
        )
    }

    private fun findOffendingLines(
        sourceDir: File,
        excludeRelativePaths: Set<String> = emptySet()
    ): List<String> =
        sourceDir
            .walkTopDown()
            .filter {
                it.isFile &&
                    it.extension in setOf("kt", "kts", "java", "groovy", "gradle") &&
                    it.relativeTo(sourceDir).invariantSeparatorsPath !in excludeRelativePaths
            }.flatMap { file ->
                file.readLines().mapIndexedNotNull { index, line ->
                    if (internalApiPattern.containsMatchIn(line)) {
                        "${file.path}:${index + 1}: ${line.trim()}"
                    } else {
                        null
                    }
                }
            }.toList()

    @Test
    fun `main sources do not import AGP internals`() {
        val offendingLines = findOffendingLines(findSourceDir("src/main"))
        assertTrue(
            offendingLines.isEmpty(),
            "AGP internal APIs must not be used in production sources. Use the public " +
                "com.android.build.api surface.\n" +
                offendingLines.joinToString("\n")
        )
    }

    @Test
    fun `test sources do not import AGP internals`() {
        val offendingLines =
            findOffendingLines(
                findSourceDir("src/test"),
                excludeRelativePaths = setOf("kotlin/validation/InternalAgpApiImportTest.kt")
            )
        assertTrue(
            offendingLines.isEmpty(),
            "AGP internal APIs must not be used in test sources. Use the public " +
                "com.android.build.api surface.\n" +
                offendingLines.joinToString("\n")
        )
    }
}
