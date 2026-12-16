// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package com.flutter.gradle

import com.android.build.api.artifact.SingleArtifact
import com.android.build.api.dsl.ApplicationExtension
import com.android.build.api.variant.AndroidComponentsExtension
import com.android.build.api.variant.ApplicationVariant
import com.android.build.api.variant.LibraryVariant
import com.android.build.api.variant.Variant
import com.flutter.gradle.FlutterPluginUtils.readPropertiesIfExist
import com.flutter.gradle.plugins.PluginHandler
import com.flutter.gradle.tasks.CopyFlutterApksTask
import com.flutter.gradle.tasks.CopyFlutterAssetsTask
import com.flutter.gradle.tasks.CopyFlutterJniLibsTask
import com.flutter.gradle.tasks.FlutterTask
import com.flutter.gradle.tasks.ManifestVersionCodeTaskHelper
import org.gradle.api.GradleException
import org.gradle.api.Plugin
import org.gradle.api.Project
import org.gradle.api.logging.Logger
import org.gradle.api.tasks.TaskProvider
import org.gradle.internal.os.OperatingSystem
import org.gradle.kotlin.dsl.support.serviceOf
import org.gradle.process.ExecOperations
import java.io.File
import java.nio.charset.StandardCharsets
import java.nio.file.Paths
import java.util.Properties
import com.android.build.api.dsl.BuildType as DslBuildType

class FlutterPlugin : Plugin<Project> {
    private var project: Project? = null
    private var flutterRoot: File? = null
    private var flutterExecutable: File? = null
    private var localEngine: String? = null
    private var localEngineHost: String? = null
    private var localEngineSrcPath: String? = null
    private var localProperties: Properties? = null
    private var engineVersion: String? = null
    private var engineRealm: String? = null
    private var pluginHandler: PluginHandler? = null

    override fun apply(project: Project) {
        this.project = project

        FlutterPluginUtils.detectApplyingKotlinGradlePlugin(project)

        // Validate that the provided Gradle, Java, AGP, and KGP versions are all within our
        // supported range. This runs before any task registration or extension configuration so
        // that unsupported dependency versions fail with DependencyVersionChecker's diagnostic
        // rather than a runtime error when calling AGP or Gradle APIs.
        val shouldSkipDependencyChecks: Boolean =
            project.hasProperty("skipDependencyChecks") &&
                project.properties["skipDependencyChecks"]?.toString()?.toBoolean() == true
        if (!shouldSkipDependencyChecks) {
            try {
                DependencyVersionChecker.checkDependencyVersions(project)
            } catch (e: DependencyValidationException) {
                throw e
            } catch (e: Exception) {
                // Possible bug in dependency checking code - warn and do not block build.
                project.logger.error(
                    "Warning: Flutter was unable to detect project Gradle, Java, " +
                        "AGP, and KGP versions. Skipping dependency version checking. Error was: " +
                        e
                )
            }
        }

        val rootProject = project.rootProject
        if (FlutterPluginUtils.isFlutterAppProject(project)) {
            addTaskForLockfileGeneration(rootProject)
        }

        val flutterRootSystemVal: String? = System.getenv("FLUTTER_ROOT")
        val flutterRootPath: String =
            resolveFlutterSdkProperty(flutterRootSystemVal)
                ?: throw GradleException(
                    "Flutter SDK not found. Define location with flutter.sdk in the " +
                        "local.properties file or with a FLUTTER_ROOT environment variable."
                )

        flutterRoot = project.file(flutterRootPath)
        if (!flutterRoot!!.isDirectory) {
            throw GradleException("flutter.sdk must point to the Flutter SDK directory")
        }

        engineVersion =
            if (FlutterPluginUtils.shouldProjectUseLocalEngine(project)) {
                "+" // Match any version since there's only one.
            } else {
                val engineStampPath =
                    Paths.get(flutterRoot!!.absolutePath, "bin", "cache", "engine.stamp")
                val engineStampContent = engineStampPath.toFile().readText().trim()
                "1.0.0-$engineStampContent"
            }

        engineRealm =
            Paths
                .get(flutterRoot!!.absolutePath, "bin", "cache", "engine.realm")
                .toFile()
                .readText()
                .trim()
        if (engineRealm!!.isNotEmpty()) {
            engineRealm += "/"
        }

        // Configure the Maven repository.
        val hostedRepository: String =
            System.getenv(FlutterPluginConstants.FLUTTER_STORAGE_BASE_URL)
                ?: FlutterPluginConstants.DEFAULT_MAVEN_HOST
        val repository: String? =
            if (FlutterPluginUtils.shouldProjectUseLocalEngine(project)) {
                project.property(PROP_LOCAL_ENGINE_REPO) as String?
            } else {
                "$hostedRepository/${engineRealm}download.flutter.io"
            }
        rootProject.allprojects {
            repositories.maven {
                url = uri(repository!!)
            }
        }

        project.apply {
            from(
                Paths.get(
                    flutterRoot!!.absolutePath,
                    "packages",
                    "flutter_tools",
                    "gradle",
                    "src",
                    "main",
                    "scripts",
                    "native_plugin_loader.gradle.kts"
                )
            )
        }

        val flutterExtension: FlutterExtension =
            project.extensions.create("flutter", FlutterExtension::class.java)

        // TODO(gmackall): is this actually a different properties file than the previous one?
        val rootProjectLocalProperties = Properties()
        val rootProjectLocalPropertiesFile = rootProject.file("local.properties")
        if (rootProjectLocalPropertiesFile.exists()) {
            rootProjectLocalPropertiesFile.reader(StandardCharsets.UTF_8).use { reader ->
                rootProjectLocalProperties.load(reader)
            }
        }
        flutterExtension.flutterVersionCode =
            rootProjectLocalProperties.getProperty("flutter.versionCode", "1")
        flutterExtension.flutterVersionName =
            rootProjectLocalProperties.getProperty("flutter.versionName", "1.0")

        this.addFlutterTasks(project)

        val propDeferredComponentNames = "deferred-component-names"
        val deferredComponentNamesValue: String? =
            project.findProperty(propDeferredComponentNames) as? String
        if (deferredComponentNamesValue != null) {
            val componentNames: Set<String> =
                deferredComponentNamesValue
                    .split(',')
                    .map { ":$it" }
                    .toSet()
            val androidExtensionAsApplicationExtension =
                FlutterPluginUtils.getAndroidApplicationExtension(project)
            // TODO(gmackall): Should we clear here? I think this is equivalent to what we used to
            //    do, but unsure. Can't use a closure.
            androidExtensionAsApplicationExtension.dynamicFeatures.clear()
            androidExtensionAsApplicationExtension.dynamicFeatures.addAll(componentNames)
        }

        FlutterPluginUtils.getTargetPlatforms(project).forEach { targetArch ->
            val abiValue: String? = FlutterPluginConstants.PLATFORM_ARCH_MAP[targetArch]
            FlutterPluginUtils
                .getAndroidExtension(project)
                .splits.abi
                .include(abiValue!!)
        }

        val flutterExecutableName = getExecutableNameForPlatform("flutter")
        flutterExecutable =
            Paths.get(flutterRoot!!.absolutePath, "bin", flutterExecutableName).toFile()

        BaseApplicationNameHandler.setBaseName(project)
        val flutterProguardRules =
            Paths
                .get(
                    flutterRoot!!.absolutePath,
                    "packages",
                    "flutter_tools",
                    "gradle",
                    "flutter_proguard_rules.pro"
                ).toFile()
        // TODO(gmackall): reconsider getting the android extension every time
        val debugBuildType: DslBuildType = FlutterPluginUtils.getAndroidExtension(project).buildTypes.getByName("debug")
        FlutterPluginUtils.getAndroidExtension(project).buildTypes.create(
            "profile",
            {
                initWith(debugBuildType)
                // TODO(gmackall): do we need to clear?
                this.matchingFallbacks.clear()
                this.matchingFallbacks.addAll(listOf("debug", "release"))
            }
        )
        if (FlutterPluginUtils.shouldShrinkResources(project)) {
            val releaseBuildType: DslBuildType = FlutterPluginUtils.getAndroidExtension(project).buildTypes.getByName("release")
            releaseBuildType.isMinifyEnabled = true
            releaseBuildType.isShrinkResources = FlutterPluginUtils.isBuiltAsApp(project)
            releaseBuildType.proguardFiles.add(
                FlutterPluginUtils.getAndroidExtension(project).getDefaultProguardFile("proguard-android-optimize.txt")
            )
            releaseBuildType.proguardFiles.add(flutterProguardRules)
            val proguardRulesPro = File("${project.projectDir}/proguard-rules.pro")
            if (proguardRulesPro.exists()) {
                releaseBuildType.proguardFiles.add(proguardRulesPro)
            }
        }

        FlutterPluginUtils.forceNdkDownload(project, flutterRootPath)

        if (FlutterPluginUtils.shouldProjectUseLocalEngine(project)) {
            // This is required to pass the local engine to flutter build aot.
            val engineOutPath: String = project.properties["local-engine-out"] as String
            val engineOut: File = project.file(engineOutPath)
            if (!engineOut.isDirectory) {
                throw GradleException("local-engine-out must point to a local engine build")
            }
            localEngine = engineOut.name
            localEngineSrcPath = engineOut.parentFile.parent

            val engineHostOutPath: String = project.properties["local-engine-host-out"] as String
            val engineHostOut: File = project.file(engineHostOutPath)
            if (!engineHostOut.isDirectory) {
                throw GradleException("local-engine-host-out must point to a local engine host build")
            }
            localEngineHost = engineHostOut.name
        }
        FlutterPluginUtils.getAndroidExtension(project).buildTypes.all {
            addFlutterDependencies(this)
        }
    }

    private fun addFlutterDependencies(buildType: DslBuildType) {
        FlutterPluginUtils.addFlutterDependencies(
            project!!,
            buildType,
            getPluginHandler(project!!),
            engineVersion!!
        )
    }

    private fun getExecutableNameForPlatform(baseExecutableName: String): String =
        if (OperatingSystem.current().isWindows) "$baseExecutableName.bat" else baseExecutableName

    private fun resolveFlutterSdkProperty(defaultValue: String?): String? {
        val propertyName = "flutter.sdk"
        if (localProperties == null) {
            localProperties =
                readPropertiesIfExist(File(project!!.projectDir.parentFile, "local.properties"))
        }
        return project?.findProperty(propertyName) as? String ?: localProperties!!.getProperty(
            propertyName,
            defaultValue
        )
    }

    private fun addTaskForLockfileGeneration(rootProject: Project) {
        rootProject.tasks.register("generateLockfiles") {
            doLast {
                rootProject.subprojects.forEach { subproject ->
                    val gradlew: String =
                        getExecutableNameForPlatform("${rootProject.projectDir}/gradlew")
                    val execOps = rootProject.serviceOf<ExecOperations>()
                    execOps.exec {
                        workingDir(rootProject.projectDir)
                        executable(gradlew)
                        args(":${subproject.name}:dependencies", "--write-locks")
                    }
                }
            }
        }
    }

    private fun addFlutterTasks(projectToAddTasksTo: Project) {
        if (projectToAddTasksTo.state.failure != null) {
            return
        }

        FlutterPluginUtils.addTaskForJavaVersion(projectToAddTasksTo)
        FlutterPluginUtils.addTaskForKGPVersion(projectToAddTasksTo)
        if (FlutterPluginUtils.isFlutterAppProject(projectToAddTasksTo)) {
            FlutterPluginUtils.addTaskForPrintBuildVariants(projectToAddTasksTo)
            FlutterPluginUtils.addTaskForPrintNdkVersion(projectToAddTasksTo)
            FlutterPluginUtils.addTasksForOutputsAppLinkSettings(projectToAddTasksTo)

            // Task required to pass command line flags for apps to the Flutter Android embedding.
            FlutterPluginUtils.addTaskForGeneratingEngineShellArgumentManifest(projectToAddTasksTo)
        }
        // Only applies to app projects. For module (aar) projects the host app's manifest is
        // the source of truth for HCPP; see addTasksForEnableHcppManifest for why injecting
        // into the library manifest would break host builds that explicitly opt out.
        FlutterPluginUtils.addTasksForEnableHcppManifest(projectToAddTasksTo)

        val targetPlatforms: List<String> =
            FlutterPluginUtils.getTargetPlatforms(projectToAddTasksTo)

        // The Android Gradle Plugin is always applied to Flutter Android projects, so its components
        // extension is expected to be present. Use getByType (not findByType) so a misconfiguration
        // fails loudly rather than silently skipping libapp.so registration.
        val androidComponents = projectToAddTasksTo.extensions.getByType(AndroidComponentsExtension::class.java)
        // `this` is shadowed inside the task configuration blocks reached from here, so capture the
        // plugin instance that owns the resolved Flutter SDK and local engine paths.
        val flutterGradlePlugin = this
        androidComponents.onVariants { variant ->
            if (shouldCompileFlutterForVariant(projectToAddTasksTo, variant)) {
                val compileTaskProvider =
                    registerFlutterCompileTask(
                        projectToAddTasksTo,
                        variant,
                        flutterGradlePlugin,
                        targetPlatforms
                    )
                registerFlutterAssetTasks(projectToAddTasksTo, variant, compileTaskProvider)
                registerFlutterJniLibsTask(projectToAddTasksTo, variant, compileTaskProvider, targetPlatforms)
                if (variant is ApplicationVariant) {
                    // Read the DSL inside `onVariants`, which AGP runs after all `finalizeDsl`
                    // callbacks have finished configuring `versionCode`.
                    val dslVersionCodes =
                        DslVersionCodes.from(FlutterPluginUtils.getAndroidApplicationExtension(projectToAddTasksTo))
                    configureApplicationOutputs(projectToAddTasksTo, variant, dslVersionCodes)
                }
            }
        }

        if (FlutterPluginUtils.isFlutterAppProject(projectToAddTasksTo)) {
            val appExtension = FlutterPluginUtils.getAndroidApplicationExtension(projectToAddTasksTo)
            configureAbis(projectToAddTasksTo, appExtension, androidComponents, targetPlatforms)
            getPluginHandler(projectToAddTasksTo).configurePlugins(engineVersion!!)
            FlutterPluginUtils.detectLowCompileSdkVersionOrNdkVersion(
                projectToAddTasksTo,
                getPluginHandler(projectToAddTasksTo).getPluginList()
            )
            return
        }
        // Flutter host module project (Add-to-app).
        warnIfHostAppProjectNameIsSet(projectToAddTasksTo)
        getPluginHandler(projectToAddTasksTo).configurePlugins(engineVersion!!)
        FlutterPluginUtils.detectLowCompileSdkVersionOrNdkVersion(
            projectToAddTasksTo,
            getPluginHandler(projectToAddTasksTo).getPluginList()
        )
    }

    private fun getPluginHandler(project: Project): PluginHandler {
        if (this.pluginHandler == null) {
            this.pluginHandler = PluginHandler(project)
        }
        return this.pluginHandler!!
    }

    companion object {
        const val PROP_LOCAL_ENGINE_REPO: String = "local-engine-repo"

        internal const val PROP_HOST_APP_PROJECT_NAME: String = "flutter.hostAppProjectName"

        /**
         * The name prefix for flutter builds. This is used to identify gradle tasks
         * where we expect the flutter tool to provide any error output, and skip the
         * standard Gradle error output in the FlutterEventLogger. If you change this,
         * be sure to change any instances of this string in symbols in the code below
         * to match.
         */
        private const val FLUTTER_BUILD_PREFIX: String = "flutterBuild"

        private fun flutterCompileTaskName(variantName: String): String =
            FlutterPluginUtils.toCamelCase(listOf("compile", FLUTTER_BUILD_PREFIX, variantName))

        /**
         * Configures flutter default abi support respecting flutter command line flags.
         */
        private fun configureAbis(
            projectToAddTasksTo: Project,
            androidExtension: ApplicationExtension,
            androidComponents: AndroidComponentsExtension<*, *, *>,
            targetPlatforms: List<String>
        ) {
            // By default, assembling APKs generates fat APKs if multiple platforms are passed.
            // Configuring split per ABI allows to generate separate APKs for each abi.
            // This is a noop when building a bundle.
            if (FlutterPluginUtils.shouldProjectSplitPerAbi(projectToAddTasksTo)) {
                androidExtension.splits.abi {
                    isEnable = true
                    reset()
                    isUniversalApk = false
                }
            } else {
                // When splits-per-abi is NOT enabled, configure abiFilters in finalizeDsl to
                // control which native libraries are included in the APK or app bundle.
                //
                // If a project includes third-party dependencies with native libraries for ABIs
                // that Flutter is not packaging (e.g. x86, or armeabi-v7a when building with
                // --target-platform=android-arm64), without matching abiFilters Google Play would
                // advertise support for those ABIs and serve installs that crash at runtime with
                // UnsatisfiedLinkError because libflutter.so is absent for those ABIs.
                //
                // Running inside finalizeDsl ensures user-specified abiFilters in defaultConfig,
                // buildTypes, or productFlavors (and custom splits.abi blocks) are already
                // evaluated and respected without requiring abiFilters.clear() or
                // -Pdisable-abi-filtering=true.
                //
                // This code does NOT affect "add-to-app" scenarios because:
                // 1. For 'flutter build aar': abiFilters have no effect since libflutter.so and libapp.so
                //    are not packaged into AAR artifacts - they are only added as dependencies
                //    in pom files.
                // 2. For project dependencies (implementation(project(":flutter"))): The Flutter
                //    Gradle Plugin is not applied to the main app subproject, so this apply()
                //    method is never called.
                val targetAbis: List<String> =
                    targetPlatforms.map { targetPlatform ->
                        FlutterPluginConstants.PLATFORM_ARCH_MAP[targetPlatform]
                            ?: throw GradleException("Invalid platform: $targetPlatform")
                    }
                val disableAbiFiltering =
                    FlutterPluginUtils.shouldProjectDisableAbiFiltering(projectToAddTasksTo)
                val logger = projectToAddTasksTo.logger
                androidComponents.finalizeDsl { _ ->
                    configureAbiWithoutSplits(
                        androidExtension,
                        targetAbis,
                        disableAbiFiltering,
                        logger
                    )
                }
            }
        }

        /**
         * Sets default ABI filters matching [targetAbis] when the project has not configured its
         * own ABI splits or `ndk.abiFilters`, and warns if user-configured filters include ABIs
         * not present in [targetAbis].
         */
        private fun configureAbiWithoutSplits(
            extension: ApplicationExtension,
            targetAbis: List<String>,
            disableAbiFiltering: Boolean,
            logger: Logger
        ) {
            // Do not set ndk.abiFilters when splits.abi is enabled in build.gradle(.kts); AGP
            // rejects combining splits.abi with ndk.abiFilters.
            if (extension.splits.abi.isEnable) {
                return
            }

            val defaultAbiFilters = extension.defaultConfig.ndk.abiFilters
            var hasProductFlavorAbiFilters = false
            for (flavor in extension.productFlavors) {
                if (flavor.ndk.abiFilters.isNotEmpty()) {
                    hasProductFlavorAbiFilters = true
                    break
                }
            }
            var hasBuildTypeAbiFilters = false
            for (buildType in extension.buildTypes) {
                if (buildType.ndk.abiFilters.isNotEmpty()) {
                    hasBuildTypeAbiFilters = true
                    break
                }
            }

            if (!disableAbiFiltering) {
                if (defaultAbiFilters.isEmpty() && !hasProductFlavorAbiFilters && !hasBuildTypeAbiFilters) {
                    defaultAbiFilters.addAll(targetAbis)
                } else if (defaultAbiFilters.isEmpty() && !hasProductFlavorAbiFilters && hasBuildTypeAbiFilters) {
                    // User configured abiFilters on specific build types (e.g. release). Keep
                    // defaultConfig empty so AGP does not union all target ABIs into those build
                    // types, and apply targetAbis to build types without explicit filters.
                    for (buildType in extension.buildTypes) {
                        if (buildType.ndk.abiFilters.isEmpty()) {
                            buildType.ndk.abiFilters.addAll(targetAbis)
                        }
                    }
                }
            }

            warnOnUnmatchedAbiFilters(extension, targetAbis, logger)
        }

        private fun warnOnUnmatchedAbiFilters(
            extension: ApplicationExtension,
            targetAbis: List<String>,
            logger: Logger
        ) {
            val targetAbiSet = targetAbis.toSet()
            val configuredAbis = linkedSetOf<String>()
            configuredAbis.addAll(extension.defaultConfig.ndk.abiFilters)
            extension.productFlavors.forEach { configuredAbis.addAll(it.ndk.abiFilters) }
            extension.buildTypes.forEach { configuredAbis.addAll(it.ndk.abiFilters) }
            val unmatchedAbis = configuredAbis.filterNot { it in targetAbiSet }
            if (unmatchedAbis.isNotEmpty()) {
                logger.warn(
                    "Warning: Android ndk.abiFilters includes ABI(s) $unmatchedAbis that are not " +
                        "in Flutter's target ABIs ($targetAbis). Native libraries from " +
                        "dependencies for those ABIs may be packaged without libflutter.so, " +
                        "which can cause UnsatisfiedLinkError crashes at runtime."
                )
            }
        }

        /**
         * Whether to configure `flutter assemble`, and everything that depends on it, for [variant].
         *
         * When a single `assemble<Variant>` task is named on the command line, Flutter is only
         * compiled for the variants that task can build. This keeps a release build from also
         * configuring (and therefore building) the debug Dart artifacts, which is what
         * [FlutterPluginUtils.shouldConfigureFlutterTask] exists to prevent. Removing it is
         * tracked by https://github.com/flutter/flutter/issues/109560, which also documents the
         * AGP behavior that made it necessary.
         *
         * Library variants (an add-to-app module) skip this check. The command line names a host
         * task such as `:app:assembleDemoStaging`, and the host's `matchingFallbacks` pick the
         * module variant it consumes, so the task name can't identify that variant. Registering
         * every library variant is safe because registration is lazy: Gradle only runs the module
         * tasks that the host build depends on.
         */
        private fun shouldCompileFlutterForVariant(
            project: Project,
            variant: Variant
        ): Boolean =
            variant is LibraryVariant ||
                FlutterPluginUtils.shouldConfigureFlutterTask(
                    project,
                    "assemble${FlutterPluginUtils.capitalize(variant.name)}"
                )

        /**
         * Registers the task that adds Flutter's assets to [variant]'s merged assets, as a
         * transform of AGP's `SingleArtifact.ASSETS`. AGP packages the transformed assets, which is
         * what puts `flutter_assets` into the APK or AAR.
         *
         * The assets are produced by [compileTaskProvider], the `flutter assemble` task registered
         * by [registerFlutterCompileTask]. That task also produces the Dart code and native
         * libraries, so it is registered by the caller rather than here.
         *
         * Flutter's assets are not registered as an assets source directory, because AGP filters
         * those with `androidResources.ignoreAssetsPattern`, whose default drops valid Flutter
         * assets such as `.env` (https://github.com/flutter/flutter/issues/196444).
         */
        private fun registerFlutterAssetTasks(
            project: Project,
            variant: Variant,
            compileTaskProvider: TaskProvider<FlutterTask>
        ) {
            val copyFlutterAssetsTaskProvider: TaskProvider<CopyFlutterAssetsTask> =
                project.tasks.register(
                    "copyFlutterAssets${FlutterPluginUtils.capitalize(variant.name)}",
                    CopyFlutterAssetsTask::class.java
                ) {
                    // registerFlutterCompileTask always sets an output directory, so this is an
                    // invariant rather than a tolerated absence. Letting the provider go absent
                    // instead would stage an empty directory and produce an APK with no
                    // flutter_assets, which fails at runtime rather than at build time.
                    intermediateDir.set(
                        project.layout.dir(
                            compileTaskProvider.map { requireNotNull(it.outputDirectory) }
                        )
                    )
                }
            variant.artifacts
                .use(copyFlutterAssetsTaskProvider)
                .wiredWithDirectories(
                    CopyFlutterAssetsTask::mergedAssetsDir,
                    CopyFlutterAssetsTask::destinationDir
                ).toTransform(SingleArtifact.ASSETS)
        }

        /**
         * Registers the task that stages Flutter's native libraries for [variant], and declares
         * the directory it stages into as a generated jniLibs source directory.
         */
        private fun registerFlutterJniLibsTask(
            project: Project,
            variant: Variant,
            compileTaskProvider: TaskProvider<FlutterTask>,
            targetPlatforms: List<String>
        ) {
            val copyJniLibsTaskProvider: TaskProvider<CopyFlutterJniLibsTask> =
                project.tasks.register(
                    "copyJniLibs$FLUTTER_BUILD_PREFIX${FlutterPluginUtils.capitalize(variant.name)}",
                    CopyFlutterJniLibsTask::class.java
                ) {
                    // registerFlutterCompileTask always sets an output directory, so an absent
                    // value would be a bug that builds an APK or AAR without libapp.so.
                    intermediateDir.set(
                        project.layout.dir(
                            compileTaskProvider.map { requireNotNull(it.outputDirectory) }
                        )
                    )
                    this.targetPlatforms.set(targetPlatforms)
                }
            variant.sources.jniLibs?.addGeneratedSourceDirectory(
                copyJniLibsTaskProvider,
                CopyFlutterJniLibsTask::destinationDir
            )
        }

        /** Registers the [FlutterTask] (the `flutter assemble` invocation) for [variant]. */
        private fun registerFlutterCompileTask(
            project: Project,
            variant: Variant,
            flutterGradlePlugin: FlutterPlugin,
            targetPlatforms: List<String>
        ): TaskProvider<FlutterTask> {
            val buildMode: String = flutterBuildModeFor(variant)
            return project.tasks.register(flutterCompileTaskName(variant.name), FlutterTask::class.java) {
                configureCompileTask(
                    project = project,
                    flutterGradlePlugin = flutterGradlePlugin,
                    buildMode = buildMode,
                    minSdkVersion = variant.minSdk.apiLevel,
                    variantName = variant.name,
                    flavorName = variant.flavorName ?: "",
                    targetPlatforms = targetPlatforms
                )
            }
        }

        /** "debug", "profile" or "release" for [variant]; debuggable custom build types are "debug". */
        private fun flutterBuildModeFor(variant: Variant): String {
            val variantBuildType =
                requireNotNull(variant.buildType) {
                    "Variant ${variant.name} has no buildType configured."
                }
            return FlutterPluginUtils.buildModeFor(variantBuildType, variant.debuggable)
        }

        /**
         * Applies the `flutter assemble` configuration to this task.
         *
         * Every value the task needs from the variant is passed in, because reading it inside the
         * configuration block would resolve against the task itself: in that scope `flavor` is the
         * task's own property, not the variant's.
         */
        private fun FlutterTask.configureCompileTask(
            project: Project,
            flutterGradlePlugin: FlutterPlugin,
            buildMode: String,
            minSdkVersion: Int,
            variantName: String,
            flavorName: String,
            targetPlatforms: List<String>
        ) {
            val compileOptions = FlutterCompileOptions.from(project)
            flutterRoot = flutterGradlePlugin.flutterRoot
            flutterExecutable = flutterGradlePlugin.flutterExecutable
            this.buildMode = buildMode
            this.minSdkVersion = minSdkVersion
            localEngine = flutterGradlePlugin.localEngine
            localEngineHost = flutterGradlePlugin.localEngineHost
            localEngineSrcPath = flutterGradlePlugin.localEngineSrcPath
            targetPath = FlutterPluginUtils.getFlutterTarget(project)
            verbose = FlutterPluginUtils.isProjectVerbose(project)
            fileSystemRoots = compileOptions.fileSystemRoots?.toTypedArray()
            fileSystemScheme = compileOptions.fileSystemScheme
            trackWidgetCreation = compileOptions.trackWidgetCreation
            targetPlatformValues = targetPlatforms
            sourceDir = FlutterPluginUtils.getFlutterSourceDirectory(project)
            intermediateDir =
                project.file(
                    project.layout.buildDirectory.dir(
                        "${FlutterPluginConstants.INTERMEDIATES_DIR}/flutter/$variantName/"
                    )
                )
            frontendServerStarterPath = compileOptions.frontendServerStarterPath
            extraFrontEndOptions = compileOptions.extraFrontEndOptions
            extraGenSnapshotOptions = compileOptions.extraGenSnapshotOptions
            splitDebugInfo = compileOptions.splitDebugInfo
            treeShakeIcons = compileOptions.treeShakeIcons
            dartObfuscation = compileOptions.dartObfuscation
            dartDefines = compileOptions.dartDefines
            performanceMeasurementFile = compileOptions.performanceMeasurementFile
            codeSizeDirectory = compileOptions.codeSizeDirectory
            deferredComponents = compileOptions.deferredComponents
            validateDeferredComponents = compileOptions.validateDeferredComponents
            flavor = flavorName
        }

        /**
         * Configures the per-ABI versionCodes of [variant] and the copy of its APKs into
         * `build/outputs/flutter-apk/`.
         */
        private fun configureApplicationOutputs(
            project: Project,
            variant: ApplicationVariant,
            dslVersionCodes: DslVersionCodes
        ) {
            configureSplitPerAbiVersionCodes(
                project,
                variant,
                dslVersionCodes.forVariant(variant.productFlavors)
            )
            registerCopyFlutterApksTask(project, variant)
        }

        /**
         * The module adds its assets to the merged assets of its own variants, so it does not
         * need the host app's project name.
         */
        private fun warnIfHostAppProjectNameIsSet(project: Project) {
            if (project.providers.gradleProperty(PROP_HOST_APP_PROJECT_NAME).isPresent) {
                project.logger.warn(
                    "Warning: The Gradle property '$PROP_HOST_APP_PROJECT_NAME' has no effect. " +
                        "Remove it from gradle.properties."
                )
            }
        }

        /**
         * Sets each `--split-per-abi` output's `versionCode` to `ABI_VERSION[abi] * 1000 + base`.
         *
         * Uses [baseVersionCode] from the DSL ([DslVersionCodes]), or falls back to
         * `android:versionCode` in the main `AndroidManifest.xml`
         * ([ManifestVersionCodeTaskHelper]). If neither sets a valid `versionCode`, the build fails
         * (see [ManifestVersionCodeTaskHelper.errorMessage]).
         *
         * With `force-version-code-ignoring-abi`, no ABI offset is added, and AGP applies
         * [baseVersionCode] if set. If the DSL sets none, each ABI output gets the main-manifest
         * `versionCode` after the same validity check. Outputs without an ABI filter are left
         * unchanged. An `onVariants` block in the app's build script runs after this one, so a
         * value it sets wins. See the "Flutter Gradle Plugin uses the Android Gradle Plugin
         * Variant API" breaking-change page (https://github.com/flutter/website/pull/14053).
         *
         * TODO(reidbaker): Link to the docs.flutter.dev page once it is published.
         * https://github.com/flutter/flutter/issues/193713
         */
        private fun configureSplitPerAbiVersionCodes(
            project: Project,
            variant: ApplicationVariant,
            baseVersionCode: Int?
        ) {
            if (!FlutterPluginUtils.shouldProjectSplitPerAbi(project)) {
                return
            }
            val ignoreAbi = FlutterPluginUtils.shouldForceVersionCodeIgnoringAbi(project)
            if (ignoreAbi && baseVersionCode != null) {
                return
            }
            // Lazily register the manifest fallback task so it is only created when the DSL omits
            // versionCode and at least one output has an ABI filter.
            val manifestVersionCode by lazy { ManifestVersionCodeTaskHelper.registerTask(project, variant) }
            // Captured by the provider below instead of variant, which the configuration cache
            // cannot store.
            val variantName = variant.name
            variant.outputs.forEach { output ->
                val abi = CopyFlutterApksTask.abiOf(output.filters)
                val abiVersionCode = FlutterPluginConstants.ABI_VERSION[abi] ?: return@forEach
                when {
                    ignoreAbi -> {
                        // Wiring the provider makes ManifestVersionCodeTask validate the
                        // versionCode before AGP's manifest task runs.
                        output.versionCode.set(manifestVersionCode)
                    }

                    baseVersionCode != null -> {
                        output.versionCode.set(splitApkVersionCode(variantName, abi, abiVersionCode, baseVersionCode))
                    }

                    else -> {
                        output.versionCode.set(
                            manifestVersionCode.map { splitApkVersionCode(variantName, abi, abiVersionCode, it) }
                        )
                    }
                }
            }
        }

        /**
         * Returns `abiVersionCode * 1000 + baseVersionCode` as the `versionCode` for the [abi]
         * split APK of [variantName].
         *
         * @throws GradleException if the sum exceeds [Int.MAX_VALUE].
         */
        internal fun splitApkVersionCode(
            variantName: String,
            abi: String,
            abiVersionCode: Int,
            baseVersionCode: Int
        ): Int =
            try {
                Math.addExact(abiVersionCode * 1000, baseVersionCode)
            } catch (e: ArithmeticException) {
                throw GradleException(
                    "Flutter cannot give the $abi split APK of variant '$variantName' a versionCode: " +
                        "${abiVersionCode * 1000} + $baseVersionCode is larger than ${Int.MAX_VALUE}, " +
                        "the largest versionCode Android allows. Lower the versionCode. If you do " +
                        "not publish these APKs on Google Play, you can instead pass " +
                        "-P ${FlutterPluginUtils.PROP_FORCE_VERSION_CODE_IGNORING_ABI}=true to give " +
                        "every split APK the versionCode $baseVersionCode.",
                    e
                )
            }

        /** Registers the copy of [variant]'s APKs into flutter-apk, run by `assemble<Variant>`. */
        private fun registerCopyFlutterApksTask(
            project: Project,
            variant: ApplicationVariant
        ) {
            val copyFlutterApksTaskProvider: TaskProvider<CopyFlutterApksTask> =
                project.tasks.register(
                    "copyFlutterApks${FlutterPluginUtils.capitalize(variant.name)}",
                    CopyFlutterApksTask::class.java
                ) {
                    apkDirectory.set(variant.artifacts.get(SingleArtifact.APK))
                    builtArtifactsLoader.set(variant.artifacts.getBuiltArtifactsLoader())
                    outputAbis.set(variant.outputs.map { CopyFlutterApksTask.abiOf(it.filters) })
                    flavorName.set(variant.flavorName?.takeIf { it.isNotEmpty() })
                    buildMode.set(flutterBuildModeFor(variant))
                    destinationDir.set(project.layout.buildDirectory.dir("outputs/flutter-apk"))
                }
            // Why this matches the assemble task by name instead of using AGP's Variant API:
            //
            // Problem: This hooks `assemble<Variant>` by matching a hardcoded task-name string in
            // `project.tasks.configureEach`. That is fragile if AGP ever renames assemble tasks.
            // (`configureEach` is still lazy and does not realize tasks; `tasks.named(Spec)` and
            // `variant.computeTaskName` are `@Incubating` in our minimum supported Gradle/AGP APIs.)
            //
            // Why we keep it for now: AGP's Variant API has no hook that guarantees a task finishes
            // before `assemble<Variant>` completes. The closest public API (`SingleArtifact.APK`
            // with `toListenTo`) wires a `finalizedBy` task onto the APK producer instead of a
            // dependency of `assemble<Variant>`. Under `--configuration-cache` parallel execution,
            // that allows user Gradle hooks attached to `assemble<Variant>` (`doLast`, `dependsOn`,
            // or `finalizedBy`) to run before `copyFlutterApks<Variant>` finishes copying APKs into
            // `build/outputs/flutter-apk/`.
            //
            // When to replace this: Remove this name-matching hook once either:
            // 1. AGP exposes a stable public Variant API hook that runs before `assemble<Variant>`
            //    completes (for example, a lifecycle hook for assemble), or
            // 2. `flutter_tools` stops relying on `assemble<Variant>` to copy APKs and invokes
            //    `copyFlutterApks<Variant>` directly.
            val assembleTaskName = "assemble${FlutterPluginUtils.capitalize(variant.name)}"
            project.tasks.configureEach {
                if (name == assembleTaskName) {
                    dependsOn(copyFlutterApksTaskProvider)
                }
            }
        }
    }

    /**
     * Returns true if the Gradle task is invoked by Android Studio.
     *
     * This is true when the property `android.injected.invoked.from.ide` is passed to Gradle.
     * This property is set by Android Studio when it invokes a Gradle task.
     */
    private fun isInvokedFromAndroidStudio(): Boolean = project?.hasProperty("android.injected.invoked.from.ide") == true
}
