#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
#
# Builds the Go core for iOS.
#
# The Go core (binding/) is compiled with gomobile into
# ios/OpenRungCore.xcframework (untracked): a static framework for devices
# and one for the simulator, with the Objective-C binding. The Swift package
# at the repository root (Package.swift) wraps it; an application adds the
# package, and Xcode links the core into the application.
#
# A copy is also zipped into dist/, so its size and checksum are on record.
#
# gomobile and gobind are installed into a scratch directory from the
# golang.org/x/mobile version pinned in binding/go.mod. Whatever gomobile is
# on PATH is never used: a fork of it would produce a different binding.
#
# Needs macOS with Xcode, and Go (the version in binding/go.mod).
#
# Environment:
#   OPENRUNG_IOS_TARGETS   gomobile targets; default: ios,iossimulator
set -eu

# The oldest iOS the Swift wrapper supports; Package.swift says the same.
ios_version=17.0
targets=${OPENRUNG_IOS_TARGETS:-ios,iossimulator}

root=$(cd "$(dirname "$0")/.." && pwd)
if ! xcrun --sdk iphoneos --show-sdk-path > /dev/null 2>&1; then
  echo "build-ios: Xcode with the iOS SDK is needed (xcode-select -p)" >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

echo "build-ios: installing the pinned gomobile"
(cd "$root/binding" && GOBIN="$work/bin" go install golang.org/x/mobile/cmd/gomobile golang.org/x/mobile/cmd/gobind)

echo "build-ios: binding the Go core for $targets"
(cd "$root/binding" && PATH="$work/bin:$PATH" \
  gomobile bind \
    -target="$targets" \
    -iosversion="$ios_version" \
    -trimpath \
    -ldflags='-s -w' \
    -o "$work/OpenRungCore.xcframework" \
    .)

framework="$root/ios/OpenRungCore.xcframework"
rm -rf "$framework"
mkdir -p "$root/ios"
cp -R "$work/OpenRungCore.xcframework" "$framework"

for library in "$framework"/*/OpenRungCore.framework/OpenRungCore; do
  slice=$(basename "$(dirname "$(dirname "$library")")")
  echo "build-ios: $slice $(lipo -archs "$library") $(wc -c < "$library" | tr -d ' ') bytes"
done

version=$(tr -d '[:space:]' < "$root/VERSION")
mkdir -p "$root/dist"
archive="$root/dist/OpenRungCore-$version.xcframework.zip"
rm -f "$archive"
(cd "$root/ios" && zip -q -r -X "$archive" OpenRungCore.xcframework)
echo "build-ios: $archive $(wc -c < "$archive" | tr -d ' ') bytes"
