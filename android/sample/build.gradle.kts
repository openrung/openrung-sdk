// SPDX-License-Identifier: MPL-2.0

import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
}

android {
    namespace = "org.openrung.sdk.sample"
    compileSdk = 36

    defaultConfig {
        applicationId = "org.openrung.sdk.sample"
        minSdk = 24
        targetSdk = 36
        versionCode = 1
        versionName = rootProject.file("../VERSION").readText().trim()
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_11)
    }
}

dependencies {
    implementation(project(":sdk"))
    implementation(libs.okhttp)
    implementation(libs.kotlinx.coroutines.android)
}
