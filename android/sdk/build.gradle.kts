// SPDX-License-Identifier: MPL-2.0

import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.kotlin.android)
}

// The Go core, as scripts/build-android.sh leaves it: the Java binding in
// libs/ and one native library per ABI in src/main/jniLibs/. Both are packed
// into this module's AAR, so an application adds one file.
val coreBinding = layout.projectDirectory.file("libs/openrung-core.jar")

android {
    namespace = "org.openrung.sdk"
    compileSdk = 36

    defaultConfig {
        minSdk = 24
        consumerProguardFiles("consumer-rules.pro")
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

kotlin {
    explicitApi()
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_11)
    }
}

tasks.named("preBuild") {
    doFirst {
        check(coreBinding.asFile.isFile) {
            "The Go core has not been built. Run scripts/build-android.sh core from the repository root."
        }
    }
}

dependencies {
    implementation(files(coreBinding))
    api(libs.kotlinx.coroutines.core)
    // The OkHttp helper is used only by applications that have OkHttp, in
    // whatever version they ship.
    compileOnly(libs.okhttp)

    testImplementation(libs.junit)
    testImplementation(libs.okhttp)
    testImplementation(libs.okhttp.tls)
    testImplementation(libs.okhttp.mockwebserver)

    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.junit)
    androidTestImplementation(libs.okhttp)
    androidTestImplementation(libs.okhttp.tls)
    androidTestImplementation(libs.okhttp.mockwebserver)
}
