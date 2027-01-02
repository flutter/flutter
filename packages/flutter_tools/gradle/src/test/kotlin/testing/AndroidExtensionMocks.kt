// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package com.flutter.gradle.testing

import com.android.build.api.dsl.ApplicationBuildType
import com.android.build.api.dsl.ApplicationExtension
import com.android.build.api.dsl.ApplicationProductFlavor
import com.android.build.api.dsl.Cmake
import com.android.build.api.dsl.ExternalNativeBuild
import com.android.build.api.dsl.LibraryBuildType
import com.android.build.api.dsl.LibraryExtension
import com.android.build.api.dsl.NdkBuild
import io.mockk.every
import io.mockk.mockk
import org.gradle.api.Action
import org.gradle.api.NamedDomainObjectContainer
import org.gradle.api.Project
import org.gradle.api.file.Directory
import org.gradle.api.file.DirectoryProperty
import java.io.File

/**
 * Mocks the Android extension for unit tests reading `compileSdk`, `ndkVersion`, or `buildTypes` via the public DSL.
 *
 * Default parameter values (e.g. `compileSdk = 35`, `ndkVersion = "29.0.13846066"`) serve as representative
 * test fixtures reflecting AGP 8.x and 9.x project configurations to avoid NPEs when tested logic reads project extensions.
 * In actual generated Flutter projects, these values are populated from template properties.
 *
 * Note: This helper also stubs `project.gradle.startParameter.taskNames` (empty) and
 * `project.gradle.startParameter.isOffline` (`false`) because plugin lifecycle and reflection bridge
 * utilities read Gradle execution parameters during project configuration.
 */
fun setUpMockAndroidExtension(
    project: Project,
    compileSdk: Int? = 35,
    compileSdkPreview: String? = null,
    ndkVersion: String? = "29.0.13846066",
    buildTypes: List<ApplicationBuildType> = emptyList()
): ApplicationExtension {
    val mockAndroidExtension = mockk<ApplicationExtension>()

    every { mockAndroidExtension.compileSdk } returns compileSdk
    every { mockAndroidExtension.compileSdkPreview } returns compileSdkPreview
    if (ndkVersion != null) {
        every { mockAndroidExtension.ndkVersion } returns ndkVersion
    }

    val container = mockk<NamedDomainObjectContainer<ApplicationBuildType>>()
    // A fresh iterator per call: the container is iterated by multiple loops.
    every { container.iterator() } answers { buildTypes.toMutableList().iterator() }
    every { container.findByName(any()) } answers {
        val name = firstArg<String>()
        buildTypes.firstOrNull { it.name == name }
    }
    every { container.create(any(), any<Action<ApplicationBuildType>>()) } answers {
        val name = firstArg<String>()
        val action = secondArg<Action<ApplicationBuildType>>()
        val created =
            mockk<ApplicationBuildType>(relaxed = true) {
                every { this@mockk.name } returns name
            }
        action.execute(created)
        created
    }
    every { mockAndroidExtension.buildTypes } returns container

    every { project.extensions.findByType(ApplicationExtension::class.java) } returns mockAndroidExtension
    every { project.extensions.findByName("android") } returns mockAndroidExtension

    every { project.gradle.startParameter.taskNames } returns emptyList()
    every { project.gradle.startParameter.isOffline } returns false

    return mockAndroidExtension
}

/**
 * Mocks the Library Android extension for unit tests reading library project configurations via the public DSL.
 */
fun setUpMockLibraryAndroidExtension(
    project: Project,
    compileSdk: Int? = 35,
    compileSdkPreview: String? = null,
    ndkVersion: String? = "29.0.13846066",
    buildTypes: List<LibraryBuildType> = emptyList()
): LibraryExtension {
    val mockLibraryExtension = mockk<LibraryExtension>()

    every { mockLibraryExtension.compileSdk } returns compileSdk
    every { mockLibraryExtension.compileSdkPreview } returns compileSdkPreview
    if (ndkVersion != null) {
        every { mockLibraryExtension.ndkVersion } returns ndkVersion
    }

    val container = mockk<NamedDomainObjectContainer<LibraryBuildType>>()
    // A fresh iterator per call: the container is iterated by multiple loops.
    every { container.iterator() } answers { buildTypes.toMutableList().iterator() }
    every { container.findByName(any()) } answers {
        val name = firstArg<String>()
        buildTypes.firstOrNull { it.name == name }
    }
    every { container.create(any(), any<Action<LibraryBuildType>>()) } answers {
        val name = firstArg<String>()
        val action = secondArg<Action<LibraryBuildType>>()
        // AGP uses one build type class for every module type, so a library build type
        // is also an ApplicationBuildType.
        val created =
            mockk<LibraryBuildType>(relaxed = true, moreInterfaces = arrayOf(ApplicationBuildType::class)) {
                every { this@mockk.name } returns name
            }
        action.execute(created)
        created
    }
    every { mockLibraryExtension.buildTypes } returns container
    every { mockLibraryExtension.externalNativeBuild } returns
        mockk<ExternalNativeBuild>(relaxed = true)

    every { project.extensions.findByType(LibraryExtension::class.java) } returns mockLibraryExtension
    every { project.extensions.findByName("android") } returns mockLibraryExtension

    every { project.gradle.startParameter.taskNames } returns emptyList()
    every { project.gradle.startParameter.isOffline } returns false

    return mockLibraryExtension
}

/**
 * Test fixture holding the mocked public DSL objects for external native build and NDK fallback tests.
 */
data class MockExternalNativeBuildConfig(
    val androidExtension: ApplicationExtension,
    val cmake: Cmake,
    val ndkBuild: NdkBuild,
    val cmakeArguments: MutableList<String>,
    val buildType: ApplicationBuildType
)

/**
 * Mocks `externalNativeBuild` (`cmake` and `ndkBuild`), `buildTypes`, and `layout.buildDirectory`
 * on a Gradle [Project] for testing NDK download and synthetic CMake fallback configuration.
 */
fun setUpMockExternalNativeBuild(
    project: Project,
    ndkVersion: String? = "29.0.13846066",
    cmakePath: File? = null,
    ndkBuildPath: File? = null,
    buildDirectory: File = File("/randomapp/build/app/")
): MockExternalNativeBuildConfig {
    val mockCmake =
        mockk<Cmake>(relaxed = true) {
            every { path } returns cmakePath
        }
    val mockNdkBuild =
        mockk<NdkBuild>(relaxed = true) {
            every { path } returns ndkBuildPath
        }
    val cmakeArguments = mutableListOf<String>()
    val mockBuildType =
        mockk<ApplicationBuildType>(relaxed = true) {
            every { name } returns "Debug"
            every { externalNativeBuild.cmake.arguments } returns cmakeArguments
        }
    val mockAndroidExtension =
        mockk<ApplicationExtension>(relaxed = true) {
            every { externalNativeBuild.cmake } returns mockCmake
            every { externalNativeBuild.ndkBuild } returns mockNdkBuild
            if (ndkVersion != null) {
                every { this@mockk.ndkVersion } returns ndkVersion
            }
            val container =
                mockk<NamedDomainObjectContainer<ApplicationBuildType>>(relaxed = true) {
                    every { iterator() } answers { mutableListOf(mockBuildType).iterator() }
                }
            every { buildTypes } returns container
        }
    every { project.extensions.findByType(ApplicationExtension::class.java) } returns mockAndroidExtension
    every { project.extensions.findByName("android") } returns mockAndroidExtension

    val mockDirectory =
        mockk<Directory> {
            every { asFile } returns buildDirectory
        }
    val mockDirectoryProperty =
        mockk<DirectoryProperty>(relaxed = true) {
            every { dir(any<String>()) } returns this
            every { get() } returns mockDirectory
        }
    every { project.layout.buildDirectory } returns mockDirectoryProperty

    every { project.gradle.startParameter.taskNames } returns emptyList()
    every { project.gradle.startParameter.isOffline } returns false

    return MockExternalNativeBuildConfig(
        androidExtension = mockAndroidExtension,
        cmake = mockCmake,
        ndkBuild = mockNdkBuild,
        cmakeArguments = cmakeArguments,
        buildType = mockBuildType
    )
}

/** A `productFlavors` container with one flavor per entry: name to versionCode (or null). */
fun mockProductFlavors(versionCodes: Map<String, Int?>): NamedDomainObjectContainer<ApplicationProductFlavor> {
    val productFlavors =
        versionCodes.map { (flavorName, flavorVersionCode) ->
            mockk<ApplicationProductFlavor> {
                every { name } returns flavorName
                every { versionCode } returns flavorVersionCode
            }
        }
    val container = mockk<NamedDomainObjectContainer<ApplicationProductFlavor>>()
    // A fresh iterator per call, so the container can be iterated more than once.
    every { container.iterator() } answers { productFlavors.toMutableList().iterator() }
    return container
}
