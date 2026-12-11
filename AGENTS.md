# OpenRung SDK — agent guide

## Public repository — censorship opsec

`openrung/openrung-sdk` is public. **Document mechanisms, never circumvention
intelligence**, including in commit messages and PR titles/bodies:

- Reachability measurements, per-front results or latencies, vantage points and dates.
- Observed censor behaviour, explanations of why fronts survive, or health assessments.
- Probing methodology or plans for undeployed fronts.
- Known-unmitigated weaknesses, including abuse or rate-limit gaps.

Keep intelligence in the private operations notes. Publicly state only the
decision, without reasons or evidence. Before committing anything that touches
how the SDK finds or reaches a broker or a relay, review the diff and commit
message as a censor would.

## Overview and code map

The SDK is what another developer's application embeds to keep its own
backends reachable. It is in-app and proxy-only: a loopback proxy, a list of
declared hosts, direct first, a relay once the direct path has failed.

All of that behaviour lives in the Go core, `sdkcore`, in
[openrung/openrung](https://github.com/openrung/openrung), with the shared
connection engine (`connectcore`). This repository holds what turns the core
into something an application can add: the gomobile binding, the platform
wrappers and a sample app. It pins released versions of the core.

| Path | Owns |
| --- | --- |
| `binding/` | Go module: the gomobile surface over `sdkcore`. Pins `sdkcore`, `connectcore`, `golang.org/x/mobile`, and repeats the Xray-core `replace`. |
| `android/sdk/` | Kotlin library (`org.openrung.sdk`): configuration, the Keystore installation key, state as a `Flow`, network callbacks, the OkHttp helper. Its AAR also carries the Go core. |
| `android/sample/` | Sample application. |
| `Package.swift`, `ios/Sources/OpenRung/` | Swift package (module `OpenRung`): configuration, the Keychain installation key, state as an `AsyncStream`, the network path monitor, the `URLSession` helper. It links the Go core from `ios/OpenRungCore.xcframework` (built, untracked). |
| `ios/Tests/OpenRungTests/` | Its tests; they run on an iOS simulator. |
| `ios/Sample/` | Sample application, with a hand-written Xcode project. |
| `scripts/` | `build-android.sh` (Go core, then AAR), `build-ios.sh` (Go core as an XCFramework), `license-gate.sh`, `license-gate-selftest.sh`. |
| `.github/workflows/` | Authoritative checks. |

## Design and changes

- Prefer the simplest design that meets the requirements. Reuse existing
  patterns; add complexity only for a concrete need.
- **No policy in the wrappers.** Routing, the replay rule, timeouts and the
  relay connection belong to `sdkcore`. If a wrapper needs different
  behaviour, change the core in `openrung/openrung`, release it, and move the
  pin here.
- **The helpers never retry a request and never resend application data.**
  Retrying is the embedding application's decision.
- **A failed SDK never breaks the application's networking.** A core that
  does not load, a refused start and a stopped SDK all leave connections
  going direct.
- `binding/go.mod` pins released modules only. Never commit a `replace` to a
  local directory. The one `replace` (Xray-core to its fork) must stay: without
  it the build links a GPL module, and the license gate fails.
- gomobile and gobind come from the `golang.org/x/mobile` version in
  `binding/go.mod`, installed by the build script into a scratch directory.
  Never use a gomobile from `PATH`.
- A new linked Go module needs a license that allows embedding in an
  application under any license, a line in `binding/extra-modules.txt` (or in
  `sdkcore`'s reviewed list) and an entry in `THIRD_PARTY_NOTICES.md`.
- Code from the GPL-licensed OpenRung repositories comes here only by a
  deliberate relicensing by the copyright holder, stated in the file's header.
  Never copy a file and change its header in passing.
- Follow [CONTRIBUTING.md](CONTRIBUTING.md): DCO sign-offs and SPDX `MPL-2.0`
  headers.

## Validation

Go from `binding/go.mod`, JDK 17, the Android SDK with the NDK version named
in `scripts/build-android.sh`; for iOS, macOS with Xcode.

| Run from | Checks |
| --- | --- |
| `binding/` | `gofmt -l .`; `go vet ./...`; `go test -race ./...` |
| Root | `sh scripts/license-gate.sh` (source; and the built libraries when they exist); `sh scripts/license-gate-selftest.sh` (needs network) |
| Root | `sh scripts/build-android.sh` (all ABIs and the AAR), or `sh scripts/build-android.sh core` with `OPENRUNG_ANDROID_TARGETS=android/arm64` while iterating |
| `android/` | `./gradlew :sdk:testDebugUnitTest :sdk:lintRelease :sample:assembleDebug` |
| `android/`, with a device or emulator | `./gradlew :sdk:connectedDebugAndroidTest` |
| Root, on macOS | `sh scripts/build-ios.sh`; `sh scripts/license-gate.sh built ios/OpenRungCore.xcframework` |
| Root, on macOS | `xcodebuild test -scheme OpenRung -destination 'platform=iOS Simulator,name=<a simulator>' -parallel-testing-enabled NO` |
| Root, on macOS | `xcodebuild build -project ios/Sample/OpenRungSample.xcodeproj -scheme OpenRungSample -destination 'generic/platform=iOS Simulator'` |

- Gradle needs the Go core first (`build-android.sh core`); it says so if it
  is missing.
- Unit tests do not load the Go core. The on-device tests do, and they are
  not part of CI: run them when the binding, the Keystore code, the network
  observer or the build changes.
- The Swift tests need the Go core first (`build-ios.sh`) and load it. **Never
  start the real core in a test in a mode that can use a relay** (`auto` or
  `always`): a declared host whose direct connection fails there, for
  instance because a name does not resolve on that machine, makes the core
  look for a relay and contact the real service. Tests start the real core
  in `off` only, and reach its proxy through `ProxyOnlyCore`, which keeps
  the engine out of reach.
- Tests that hand the real core's proxy a name use `api.localhost`, and skip where it
  does not resolve to the machine; CI adds it to the hosts file. The
  Keychain test skips too (a package's test process has no keychain); the
  sample app is where the key is exercised.
- CI does not run `WebViewTests`: a web view's first page takes minutes to
  begin on the runner, whatever the SDK does. Run the whole suite on a Mac,
  where that test takes seconds, whenever the helper, the proxy
  configuration or `DeclaredHosts` changes.
- A session's proxy configuration is fixed when the session is created, and
  the system's host matching is wider than the SDK's. `HelperTests` pins
  both as measured; if a new iOS changes them, change the README with the
  test.
- Behaviour against a real broker and relays is tested where the core lives
  (the network lab in `openrung/openrung`), not here.
- Report what ran and any skips.

## User responses

Keep responses short, concise and direct. Lead with the result and include only
what the user needs to know: relevant changes, validation, and any limitations or
required action. Skip internal deliberation, process narration and repeated summaries.

## Further reading

[README](README.md) for embedding and limits;
[sdkcore](https://github.com/openrung/openrung/tree/main/sdkcore) for how the
core routes and when a failing connection moves to a relay. Keep this guide
brief and update it when paths or workflows change.
