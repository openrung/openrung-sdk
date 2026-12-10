#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
#
# License gate for the SDK.
#
# Applications under any license embed this SDK, so nothing with a strong
# copyleft license may be linked into it. The gate has two halves.
#
#   source  Runs the gate that ships with the pinned sdkcore
#           (license-gate.sh and linked-modules.txt in that module) on the
#           binding package. It lists the modules the package links on every
#           platform the SDK ships on, and fails on any module under
#           github.com/sagernet/ and on any module that is in neither
#           sdkcore's reviewed list nor binding/extra-modules.txt.
#
#           Released Xray-core links a GPL module from its core dial path;
#           the fork named in binding/go.mod removes it. This half is what
#           fails when that replace directive is missing.
#
#   built   Reads the module list the Go linker recorded in each native
#           library the build scripts produced (libgojni.so for each Android
#           ABI, and each architecture of each slice of the iOS
#           XCFramework), and applies the same two rules. This covers what
#           the source half cannot see: the code gomobile generates, and the
#           build as it was really made. It also fails when a module was
#           replaced by a local directory, when the library was not built
#           from the Xray-core fork, and when THIRD_PARTY_NOTICES.md does
#           not name a linked module at the version that was linked.
#
# Usage: license-gate.sh [source [module-dir] | built [jniLibs-dir | xcframework]]
#
# With no arguments it runs the source half, and the built half too for the
# native libraries that exist. "built" alone checks every native library that
# exists and fails when there is none.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
binding="$root/binding"
extra="$binding/extra-modules.txt"
default_libs="$root/android/sdk/src/main/jniLibs"
default_framework="$root/ios/OpenRungCore.xcframework"
notices="$root/THIRD_PARTY_NOTICES.md"

# The gate script and the reviewed list come from the sdkcore version this
# repository pins, so the two can never disagree.
sdkcore_dir() {
  (cd "$binding" && go mod download github.com/openrung/openrung/sdkcore &&
    go list -m -f '{{.Dir}}' github.com/openrung/openrung/sdkcore)
}

source_gate() {
  module=${1:-$binding}
  sh "$(sdkcore_dir)/license-gate.sh" "$module" . "$extra"
}

# The reviewed modules, one path a line.
reviewed_modules() {
  for list in "$(sdkcore_dir)/linked-modules.txt" "$extra"; do
    sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "$list" | awk '{print $1}'
  done | sort -u
}

# check_library <name> <module-info>: applies the rules to one native library.
# <module-info> holds the lines the Go linker recorded: "dep" lines are the
# modules that were linked; "=>" lines are the modules that replaced them.
# Uses $work/reviewed and $self, and sets status=1 on a finding.
check_library() {
  name=$1
  info=$2
  # The build's main module is the one gomobile generates; this binding is a
  # dependency of it, replaced by the directory it was built from.
  awk -v self="$self" '
    $1 == "dep" { previous = $2; if ($2 != self) print $2 }
    $1 == "=>" && previous != self { print $2 }
  ' "$info" | sort -u > "$work/modules"
  if [ ! -s "$work/modules" ]; then
    echo "license gate: $name records no modules at all; that cannot be right" >&2
    exit 1
  fi
  found_before=$status
  # Any other module replaced by a directory is a development override,
  # which a build that ships must not contain.
  if grep '^[/.]' "$work/modules" > "$work/local"; then
    echo "license gate: $name was built with a module replaced by a local directory:" >&2
    sed 's/^/  /' "$work/local" >&2
    status=1
  fi
  if grep '^github\.com/sagernet/' "$work/modules" > "$work/forbidden"; then
    echo "license gate: $name links a module that must never be linked:" >&2
    sed 's/^/  /' "$work/forbidden" >&2
    status=1
  fi
  # A replacement is checked under the path it replaces, except the
  # Xray-core fork, which the reviewed list knows by the upstream path.
  if grep -v -e '^github\.com/sagernet/' -e '^[/.]' "$work/modules" |
      grep -v -x -F 'github.com/openrung/xray-core' |
      grep -v -x -F -f "$work/reviewed" > "$work/unreviewed"; then
    echo "license gate: $name links modules that are not in a reviewed list:" >&2
    sed 's/^/  /' "$work/unreviewed" >&2
    status=1
  fi
  if ! awk '$1 == "=>" && $2 == "github.com/openrung/xray-core"' "$info" | grep -q .; then
    echo "license gate: $name was not built from the Xray-core fork named in binding/go.mod" >&2
    status=1
  fi
  # The notices an application passes on must name what was really linked:
  # each module, at the version in this library. A replacement is named
  # by its own path and version.
  awk -v self="$self" '
    $1 == "dep" { previous = $2; if ($2 != self) print $2, $3 }
    $1 == "=>" && previous != self { print $2, $3 }
  ' "$info" | while read -r path version; do
    if ! grep -q -F -- "\`$path\` $version" "$notices"; then
      echo "  $path $version"
    fi
  done | sort -u > "$work/unnoticed"
  if [ -s "$work/unnoticed" ]; then
    echo "license gate: $name links modules that THIRD_PARTY_NOTICES.md does not name at that version:" >&2
    cat "$work/unnoticed" >&2
    status=1
  fi
  if [ "$status" -eq "$found_before" ] && [ "$status" -eq 0 ]; then
    echo "license gate: $name links $(wc -l < "$work/modules" | tr -d ' ') modules, all reviewed and all in the notices"
  fi
}

# The Android libraries: one shared library for each ABI, which "go version"
# reads.
android_libraries() {
  for library in "$1"/*/libgojni.so; do
    [ -f "$library" ] || continue
    found=1
    name=${library#"$1"/}
    if ! go version -m "$library" > "$work/info" 2> "$work/err"; then
      echo "license gate: cannot read the module list of $name:" >&2
      cat "$work/err" >&2
      exit 1
    fi
    check_library "$name" "$work/info"
  done
}

# The iOS XCFramework: one static library for each slice, with one or more
# architectures. "go version" does not read a static library, so the same
# lines are taken from the library itself, where the linker put them as text.
ios_libraries() {
  tab=$(printf '\t')
  for library in "$1"/*/*.framework/*; do
    [ -f "$library" ] || continue
    case "$(basename "$library")" in Info.plist) continue ;; esac
    slice=$(basename "$(dirname "$(dirname "$library")")")
    for arch in $(lipo -archs "$library"); do
      found=1
      thin="$work/thin"
      if ! lipo "$library" -thin "$arch" -output "$thin" 2> /dev/null; then
        thin=$library # one architecture only
      fi
      LC_ALL=C grep -a -E "^(dep|=>)$tab" "$thin" > "$work/info" || true
      check_library "$(basename "$1")/$slice ($arch)" "$work/info"
    done
  done
}

built_gate() {
  target=${1:-}
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  reviewed_modules > "$work/reviewed"
  self=$(cd "$binding" && go list -m)

  found=0
  status=0
  case "$target" in
    "")
      android_libraries "$default_libs"
      ios_libraries "$default_framework"
      ;;
    *.xcframework | *.xcframework/)
      ios_libraries "${target%/}"
      ;;
    *)
      android_libraries "$target"
      ;;
  esac
  if [ "$found" -eq 0 ]; then
    echo "license gate: no native libraries under ${target:-$default_libs or $default_framework}; run scripts/build-android.sh or scripts/build-ios.sh first" >&2
    exit 1
  fi
  return $status
}

case "${1:-}" in
  source)
    source_gate "${2:-}"
    ;;
  built)
    built_gate "${2:-}"
    ;;
  "")
    source_gate
    if ls "$default_libs"/*/libgojni.so > /dev/null 2>&1 || [ -d "$default_framework" ]; then
      built_gate
    fi
    ;;
  *)
    echo "usage: license-gate.sh [source [module-dir] | built [jniLibs-dir | xcframework]]" >&2
    exit 2
    ;;
esac
