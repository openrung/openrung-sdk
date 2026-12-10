#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
#
# Proves that the license gate still catches the mistake it exists for: a
# binding module without the Xray-core replace directive. It removes the
# directive from a scratch copy of the module, lets Go resolve the released
# Xray-core instead, and requires the gate to fail and to name the module
# that must never be linked.
#
# Needs network access (the released Xray-core is not otherwise downloaded).
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir "$work/binding"
cp "$root"/binding/*.go "$root"/binding/go.mod "$root"/binding/go.sum "$work/binding/"
(cd "$work/binding" &&
  go mod edit -dropreplace github.com/xtls/xray-core &&
  go mod tidy > /dev/null 2>&1)

if sh "$root/scripts/license-gate.sh" source "$work/binding" > "$work/out" 2>&1; then
  echo "license gate selftest: the gate passed a module without the Xray-core replace directive" >&2
  cat "$work/out" >&2
  exit 1
fi
if ! grep -q '^  github\.com/sagernet/' "$work/out"; then
  echo "license gate selftest: the gate failed, but not for the linked GPL module:" >&2
  cat "$work/out" >&2
  exit 1
fi
echo "license gate selftest: without the replace directive the gate fails, naming:"
grep '^  github\.com/sagernet/' "$work/out"
