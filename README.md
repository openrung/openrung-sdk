<div align="center">

<a href="https://openrung.org">
  <img src="docs/openrung-mark.svg" alt="OpenRung logo" width="120">
</a>

# OpenRung SDK

**Keep your app's backends reachable on censored networks.**

An in-app SDK for Android and iOS. Your app declares its own backend hosts;
when the direct path to one is blocked, the SDK carries those connections
through an OpenRung relay. No VPN, no permission prompt, no change to the
rest of the device.

[![Website](https://img.shields.io/badge/website-openrung.org-1d8a4f)](https://openrung.org)
[![License: MPL-2.0](https://img.shields.io/badge/license-MPL--2.0-blue)](LICENSE)
[![Android](https://img.shields.io/badge/Android-minSdk%2024-3DDC84?logo=android&logoColor=white)](#android)
[![iOS](https://img.shields.io/badge/iOS-17%2B-000000?logo=apple&logoColor=white)](#ios)
[![Status](https://img.shields.io/badge/status-pre--release-orange)](#status)

[Showcase](#showcase) · [Android](#android) · [iOS](#ios) · [Good to know](#good-to-know) · [Privacy](#what-the-sdk-sends) · [sdkcore](https://github.com/openrung/openrung/tree/main/sdkcore) · [Report an issue](https://github.com/openrung/openrung-sdk/issues)

</div>

---

## How it works

```mermaid
flowchart LR
    app["📱 Your app<br/>(OkHttp / URLSession)"]
    proxy["🔌 SDK loopback proxy"]
    backend["🖥️ Your backend"]
    relay["🔁 OpenRung relay"]
    other["🌐 Every other host"]

    app -- "declared hosts" --> proxy
    app -- "always direct" --> other
    proxy -- "direct first" --> backend
    proxy -. "once direct fails" .-> relay
    relay -.-> backend
```

- 📦 **In-app and proxy-only** — a loopback proxy that only your app can use.
- 🎯 **Your backends only** — connections to undeclared hosts never touch the SDK.
- ⚡ **Direct first** — a relay is used only after the direct path fails, and
  the direct path is tried again when the network changes.
- 🔒 **TLS stays end to end** — certificate pinning keeps working; a relay sees
  only the host name and ciphertext.
- 🧯 **Fails safe** — if the SDK can't load, isn't started or is stopped, your
  app's connections simply go direct.

### Status

> [!WARNING]
> **Pre-release.** There are no published artifacts yet: build the Android AAR
> and the iOS XCFramework from this repository. The API may still change, and
> the iOS side has mostly run on the simulator. The service is not yet open to
> third-party apps — **talk to the [OpenRung Foundation](https://openrung.org)
> before shipping an app with the SDK.**

---

## Showcase

Two open-source apps, built with the SDK for Android and iOS. Each one tries
the direct path first and moves its own backend's connections to a relay only
when that fails.

<table>
<tr>
<td align="center" width="50%">
<img src="docs/showcase/wikirung.png" alt="WikiRung" width="260"><br>
<b>WikiRung</b><br>
The Wikipedia app, with the SDK on its shared HTTP client.<br>
Android: <a href="https://github.com/openrung/wikirung-android/releases/latest/download/WikiRung-arm64.apk">APK</a> ·
<a href="https://github.com/openrung/wikirung-android/blob/main/OPENRUNG.md">what changed</a><br>
iOS: <a href="https://github.com/openrung/wikirung-ios/blob/main/OPENRUNG.md">source</a>
</td>
<td align="center" width="50%">
<img src="docs/showcase/telerung.png" alt="TeleRung" width="260"><br>
<b>TeleRung</b><br>
An unofficial Telegram client: the SDK's proxy given to Telegram's network layer.<br>
Android: <a href="https://github.com/openrung/telerung-android/releases/latest/download/TeleRung-arm64.apk">APK</a> ·
<a href="https://github.com/openrung/telerung-android/blob/main/openrung/README.md">what changed</a><br>
iOS: <a href="https://github.com/openrung/telerung-ios#readme">source</a>
</td>
</tr>
</table>

The iOS versions are source only: build them with your own signing team.
Both APKs are for arm64 phones on Android 8.0 or later and are signed by the
OpenRung Foundation; each release lists its SHA-256. Use a test account in
TeleRung. Neither app is made or endorsed by the Wikimedia Foundation or
Telegram.

<sub>The WikiRung screenshot shows Wikipedia's article
<a href="https://en.wikipedia.org/wiki/Moon">Moon</a> (CC BY-SA 4.0) with a
photograph by Gregory H. Revera
(<a href="https://commons.wikimedia.org/wiki/File:FullMoon2010.jpg">CC BY-SA 3.0</a>);
the screenshot is shared under CC BY-SA 4.0.</sub>

---

## Android

**Requires** `minSdk` 24. To build: Go (version in [`binding/go.mod`](binding/go.mod)),
JDK 17, and the Android SDK with the NDK named in
[`scripts/build-android.sh`](scripts/build-android.sh).

**1. Build the AAR**

```bash
sh scripts/build-android.sh   # → dist/openrung-sdk-android-<version>.aar
```

**2. Add it to your app**

```kotlin
dependencies {
    implementation(files("libs/openrung-sdk-android-0.3.3.aar"))
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2")
    implementation("com.squareup.okhttp3:okhttp:4.12.0") // tested with 4.12 and 5.5
}
```

**3. Start it**, once, in your `Application`:

```kotlin
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        OpenRung.start(this, OpenRungConfig(hosts = listOf("api.example.org", "*.cdn.example.org")))
    }
}
```

**4. Route your OkHttp client through it** — apply it last, on the client you share:

```kotlin
val client = OkHttpClient.Builder()
    // ... your configuration ...
    .openRung()
    .build()
```

**5. Observe the state** (optional):

```kotlin
OpenRung.state.collect { state -> /* IDLE, DIRECT, CONNECTING, RELAYED, FAILED */ }
```

<details>
<summary><b>Android details</b></summary>

- `start` returns `false` if the native library can't load; networking is then
  exactly what it would be without the SDK. The first call takes some tens of
  milliseconds, so call it off the main thread if that matters.
- Call `start` again to change the configuration, and `OpenRung.stop()` to end
  relaying. In a multi-process app, start it in each process that talks to your
  backends.
- `openRung()` can be applied before `start`. It replaces any proxy, proxy
  selector or proxy authenticator set earlier. For declared hosts the SDK does
  the DNS lookup, so your custom `Dns` and the device proxy setting don't apply
  to them, and a failed connection surfaces as an `IOException` from `CONNECT`.
- Open connections keep their path. After changing mode, call
  `client.connectionPool.evictAll()` **off the main thread**; calls still in
  flight keep their connections until they finish.
- The AAR adds the `INTERNET` and `ACCESS_NETWORK_STATE` permissions and its
  own R8/ProGuard keep rules.
- **Other HTTP stacks:** use `OpenRung.proxy` (host, port, user, password; HTTP
  `CONNECT` and SOCKS5). Pass host names, not resolved addresses, and call
  `OpenRung.reportFailure(host)` when a TLS handshake with a declared host fails.

</details>

The [Android sample](android/sample) shows all of this on one screen.

---

## iOS

**Requires** iOS 17. To build: macOS with Xcode, and Go (version in
[`binding/go.mod`](binding/go.mod)).

**1. Build the core**

```bash
sh scripts/build-ios.sh   # → ios/OpenRungCore.xcframework
```

**2. Add it to your app** — in Xcode, *File → Add Package Dependencies → Add
Local*, pick this checkout and link the `OpenRung` product. It adds no
entitlement and no network extension.

**3. Start it** — **before** creating the sessions that should use it:

```swift
import OpenRung

@main
struct MyApp: App {
    init() {
        _ = try? OpenRung.start(OpenRungConfig(hosts: ["api.example.org", "*.cdn.example.org"]))
    }
}
```

**4. Route your `URLSession` through it**

```swift
let configuration = URLSessionConfiguration.default
configuration.openRung()
let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
```

**5. Report TLS failures** — the SDK can't see them on its own, since TLS is end
to end:

```swift
func urlSession(_ session: URLSession, task: URLSessionTask,
                didFinishCollecting metrics: URLSessionTaskMetrics) {
    if let error = task.error { OpenRung.reportFailure(error) }
}
```

If you pin certificates, also call `OpenRung.reportFailure(host: challenge.protectionSpace.host)`
where you reject the server: a cancelled challenge is otherwise indistinguishable
from any other cancellation.

**6. Observe the state** (optional):

```swift
for await state in OpenRung.states { /* .idle, .direct, .connecting, .relayed, .failed */ }
```

<details>
<summary><b>iOS details</b></summary>

- `start` throws `OpenRungConfigurationError` for a refused configuration (a
  running SDK keeps its previous one), and returns `false` if the loopback proxy
  can't be set up.
- **A session copies its configuration when it is created.** Sessions created
  before `start`, or before a restart with different hosts, don't follow the
  change: create new ones. After `stop()`, older sessions keep working, but
  through the proxy, which then connects direct.
- `URLSession.shared` can't be configured, and background configurations run
  outside your process: neither is covered.
- **Web views:** before the first load, set
  `webViewConfiguration.websiteDataStore.proxyConfigurations = OpenRung.proxyConfigurations`.
- **Other stacks:** use `OpenRung.proxy` and `OpenRung.reportFailure(host:)`.
  `AVPlayer` can't take a proxy, so media stays direct.
- **Host matching is wider than the SDK's.** iOS sends a declared name, every
  name below it and every name above it to the proxy (for `api.example.org`:
  `example.org` and `a.api.example.org` too). The SDK opens those direct; they
  are never relayed.
- **Plain `http://`** to a declared host reaches the proxy too, which always
  opens port 80 direct.
- A refused connection arrives as an `NSURLError` (typically -1005); the system
  doesn't fall back to direct.
- The installation key lives in the Keychain and survives app deletion. Apps
  sharing their *first* keychain access group share the key and count as one
  installation; put the app's own group first to keep them apart.
- After a long suspension, a request in the first seconds back can fail once
  while the proxy rebinds its port.
- Two networks with the same interface and router addresses look like one
  network unless the connection drops in between.

</details>

The [iOS sample](ios/Sample) shows all of this on one screen.

---

## Configuration

Both platforms take the same `OpenRungConfig`:

| Field | Default | Meaning |
| --- | --- | --- |
| `hosts` | — | Your backends: exact names, or `*.suffix` for every name below a suffix (the suffix itself is a separate entry). Addresses, ports, URLs and whole TLDs are refused. |
| `mode` | `AUTO` | `AUTO`: direct first, relay once direct fails; contacts nothing until a host needs a relay. `ALWAYS`: relay every connection to a declared host (except port 80) from `start` on. `OFF`: everything direct, contacts nothing. |
| `telemetry` | `true` | Report relay-connection outcomes to the broker. Relaying works the same with it off. |
| `brokerUrl` / `brokerURL` | built-in | Override the broker. |
| `logger` | none | Engine log lines. Leave unset in release builds. |

---

## Good to know

**Only traffic through the helper is covered.** Anything using another stack —
web views (unless configured), media players, `HttpURLConnection`, push, maps,
analytics SDKs — goes direct unless you wire it to `OpenRung.proxy`. The SDK
carries TCP only (no HTTP/3), and **port 80 is never relayed**. Plain HTTP on
another port can be, and a relay could read it: use TLS.

**The SDK never retries or resends your data.** A failing connection is moved to
a relay invisibly only if nothing could have reached the backend (the
connection never opened, or only a lone TLS ClientHello was sent and nothing
came back). Otherwise it
fails normally and the *next* connection uses the relay. Retrying is your call.

**The first request to a blocked host can be slow.** It waits for the direct
attempt to fail, then for a relay:

| Wait | Limit |
| --- | --- |
| Opening the direct connection | 5 s |
| First byte back on the direct path | 5 s |
| A relay connection becoming available | 30 s |
| First byte back through a relay | 15 s |

OkHttp's default 10 s read timeout can fail that first request with a
`SocketTimeoutException` (`URLSession`'s 60 s default covers it). The relay
keeps coming up, and later requests go straight to it until the network
changes. To smooth this over: raise the read timeout (the sample uses 45 s),
retry safe requests, show `CONNECTING` in your UI, or use `ALWAYS` where you
already know direct is blocked. When the SDK gives up, `CONNECT` returns 502/504
or the connection resets — never a truncated "successful" response.

**Relay failover is automatic.** If a relay stops answering, its open
connections fail and the SDK moves to another relay (state goes `CONNECTING`
→ `RELAYED`). `FAILED` means no relay could be reached; direct traffic is
unaffected.

**One Go runtime per app.** The core is built with gomobile, and an app can't
contain two gomobile libraries (duplicate `libgojni.so` on Android, duplicate Go
runtime on iOS).

**Size.** About 6 MB compressed per device (≈17 MB of native code per ABI).
The full Android AAR is ≈26 MB; the iOS XCFramework ≈60 MB, since it holds
three architectures.

---

## What the SDK sends

Nothing leaves the device until a relay is first needed (in `AUTO`, when a
declared host needs one; in `ALWAYS`, at `start`). From then on:

| Recipient | What | With `telemetry = false` |
| --- | --- | --- |
| **OpenRung broker** | Relay lookups; enrolment with a device-held P-256 key (Android Keystore / iOS Keychain, Secure Enclave where available); telemetry events | No telemetry, no client or session IDs |
| **OpenRung relay** | Connections to declared hosts that need it — destination host name and ciphertext only | Same |
| **`ipwho.is`** | One direct request per relay connection attempt, to learn the device's public address, country, city and network operator | Not contacted |
| **`www.gstatic.com`, `cp.cloudflare.com`** | `generate_204` connectivity checks, through the relay | Same |

**Telemetry events** record each step of a relay connection (attempt, success,
failure, failover, end, periodic). They carry a random per-installation client
ID, session and relay IDs, the lookup result above (**public IP, country, city,
network operator**), SDK version, platform, OS, CPU architecture, time zone,
locale, and timings. They never carry destinations, requests or anything about
what your app does. Unsent events are stored in non-backed-up app storage and
uploaded by a later session.

You own what you tell your users about this.

---

## Building and testing

```bash
(cd binding && gofmt -l . && go vet ./... && go test -race ./...)
sh scripts/build-android.sh                       # all ABIs + AAR
sh scripts/license-gate.sh                        # no GPL code linked
(cd android && ./gradlew :sdk:testDebugUnitTest :sample:assembleDebug)
(cd android && ./gradlew :sdk:connectedDebugAndroidTest)   # device or emulator
```

While iterating: `OPENRUNG_ANDROID_TARGETS=android/arm64 sh scripts/build-android.sh core`.

On a Mac:

```bash
sh scripts/build-ios.sh
xcodebuild test -scheme OpenRung \
    -destination 'platform=iOS Simulator,name=iPhone 17' -parallel-testing-enabled NO
xcodebuild build -project ios/Sample/OpenRungSample.xcodeproj -scheme OpenRungSample \
    -destination 'generic/platform=iOS Simulator'
```

Drive the samples from the command line:

```bash
adb shell am start -n org.openrung.sdk.sample/.MainActivity \
    --es hosts 'example.org' --es mode auto --es url 'https://example.org/'
xcrun simctl launch --console booted org.openrung.sdk.sample \
    -hosts example.org -mode auto -url https://example.org/
```

## Repository layout

```text
binding/            Go module: the gomobile surface over sdkcore
android/sdk/        Kotlin library (org.openrung.sdk)
android/sample/     Android sample app
Package.swift       Swift package (module OpenRung)
ios/Sources/        Swift sources
ios/Tests/          Swift tests (iOS simulator)
ios/Sample/         iOS sample app
scripts/            Build scripts and the license gate
```

Routing, retries and timeouts live in the Go core,
[`sdkcore`](https://github.com/openrung/openrung/tree/main/sdkcore), in the
main OpenRung repository; this repository pins its releases.

## License

[MPL-2.0](LICENSE), © OpenRung Foundation. Your app's own code stays under your
license; changes to the SDK's files are published under MPL-2.0.

The SDK links no GPL code: Xray-core is replaced by
[openrung/xray-core](https://github.com/openrung/xray-core) (the same release
minus its GPL imports), and [`scripts/license-gate.sh`](scripts/license-gate.sh)
enforces it on every build. **Apps that ship the SDK must include
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).**

Contributions welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).
