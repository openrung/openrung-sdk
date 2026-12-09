#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
#
# Builds the Android SDK.
#
#   1. The Go core (binding/) is compiled with gomobile into a Java binding
#      and one native library per ABI, and unpacked into the Gradle library
#      module (android/sdk/libs and android/sdk/src/main/jniLibs, both
#      untracked).
#   2. Gradle builds the library module into one AAR that contains the
#      Kotlin wrapper, the Java binding and the native libraries, and copies
#      it to dist/.
#
# gomobile and gobind are installed into a scratch directory from the
# golang.org/x/mobile version pinned in binding/go.mod. Whatever gomobile is
# on PATH is never used: a fork of it would produce a different binding.
#
# Usage: build-android.sh [core]
#   core   stop after step 1 (what the unit tests and the license gate need)
#
# Environment:
#   ANDROID_HOME               the Android SDK (or ANDROID_SDK_ROOT)
#   OPENRUNG_ANDROID_TARGETS   gomobile targets; default: all four ABIs
set -eu

ndk_version=29.0.14206865
android_api=24
targets=${OPENRUNG_ANDROID_TARGETS:-android/arm64,android/arm,android/amd64,android/386}

root=$(cd "$(dirname "$0")/.." && pwd)
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}
if [ -z "$sdk" ] || [ ! -d "$sdk" ]; then
  echo "build-android: set ANDROID_HOME to the Android SDK" >&2
  exit 1
fi
ndk="$sdk/ndk/$ndk_version"
if [ ! -d "$ndk" ]; then
  echo "build-android: NDK $ndk_version is not installed. Install it with:" >&2
  echo "  sdkmanager 'ndk;$ndk_version'" >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

echo "build-android: installing the pinned gomobile"
(cd "$root/binding" && GOBIN="$work/bin" go install golang.org/x/mobile/cmd/gomobile golang.org/x/mobile/cmd/gobind)

echo "build-android: binding the Go core for $targets"
# The linker flag keeps the libraries loadable on devices with 16 KB pages.
(cd "$root/binding" && PATH="$work/bin:$PATH" ANDROID_HOME="$sdk" ANDROID_NDK_HOME="$ndk" \
  gomobile bind \
    -target="$targets" \
    -androidapi "$android_api" \
    -javapkg org.openrung.sdk \
    -trimpath \
    -ldflags='-s -w -extldflags=-Wl,-z,max-page-size=16384' \
    -o "$work/core.aar" \
    .)

mkdir "$work/core"
(cd "$work/core" && unzip -q "$work/core.aar")
module="$root/android/sdk"
rm -rf "$module/libs" "$module/src/main/jniLibs"
mkdir -p "$module/libs" "$module/src/main/jniLibs"
cp "$work/core/classes.jar" "$module/libs/openrung-core.jar"
cp -R "$work/core/jni/." "$module/src/main/jniLibs/"

for library in "$module"/src/main/jniLibs/*/libgojni.so; do
  abi=$(basename "$(dirname "$library")")
  echo "build-android: $abi libgojni.so $(wc -c < "$library" | tr -d ' ') bytes"
done

if [ "${1:-}" = core ]; then
  exit 0
fi

version=$(tr -d '[:space:]' < "$root/VERSION")
echo "build-android: building the AAR"
(cd "$root/android" && ANDROID_HOME="$sdk" ./gradlew --no-daemon -q :sdk:assembleRelease)
mkdir -p "$root/dist"
aar="$root/dist/openrung-sdk-android-$version.aar"
cp "$module/build/outputs/aar/sdk-release.aar" "$aar"
echo "build-android: $aar $(wc -c < "$aar" | tr -d ' ') bytes"
