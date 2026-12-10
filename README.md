# OpenRung SDK

An SDK that an application embeds so that **its own backends stay reachable
for its users on networks that refuse the direct path to them**.

- **In-app and proxy-only.** No VPN, no VPN permission, no prompt, nothing
  changes for the rest of the device. The SDK runs a proxy on the loopback
  interface that only the embedding application can use.
- **Own backends only.** The application declares the hosts that are its
  backends. Only connections to those hosts are ever carried through an
  OpenRung relay; every other connection goes direct, always.
- **Direct first.** A declared host is reached directly while that works. It
  goes through a relay only once the direct path has failed, and the direct
  path is tried again when the device changes network.
- **TLS stays end to end** between the application and its backend.
  Certificate pinning keeps working; a relay sees the destination host name
  and ciphertext.

**Status: pre-release.** Android only so far (iOS is next). There is no
published artifact: the AAR is built from this repository. The API may still
change. The service side for third-party applications is not open yet; talk
to the OpenRung Foundation before shipping an application with the SDK.

The behaviour described here lives in the Go core,
[`sdkcore`](https://github.com/openrung/openrung/tree/main/sdkcore), in the
main OpenRung repository. This repository is the part an application adds:
the gomobile binding of that core, the Kotlin wrapper and a sample app.

## Embedding on Android

Requirements: `minSdk` 24. The AAR carries native code for `arm64-v8a`,
`armeabi-v7a`, `x86_64` and `x86`, loadable on devices with 16 KB pages.

### 1. Build the AAR

```bash
sh scripts/build-android.sh
```

It needs Go (the version in `binding/go.mod`), JDK 17, and the Android SDK
(`ANDROID_HOME`) with the NDK version named at the top of the script. The
result is `dist/openrung-sdk-android-<version>.aar`: one file with the Kotlin
wrapper, the Java binding and the Go core.

### 2. Add it to the application

```kotlin
dependencies {
    implementation(files("libs/openrung-sdk-android-0.2.3.aar"))
    // The AAR does not bring these; use the versions the application has.
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2")
    implementation("com.squareup.okhttp3:okhttp:4.12.0") // for the OkHttp helper
}
```

The helper is compiled and tested against OkHttp 4.12. It has also been run,
unchanged, in an application on OkHttp 5.5.

The AAR's manifest adds two normal permissions, `INTERNET` and
`ACCESS_NETWORK_STATE`, and its consumer rules keep what a code shrinker must
keep.

### 3. Start it

```kotlin
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        OpenRung.start(
            this,
            OpenRungConfig(hosts = listOf("api.example.org", "*.cdn.example.org")),
        )
    }
}
```

- **Hosts** are exact names, or `*.suffix` for every name below a suffix (the
  suffix itself is a separate entry). Addresses, ports, URLs and patterns for
  a whole top-level domain are refused with an `IllegalArgumentException`.
- **Modes.** `AUTO` (the default) is direct first. `ALWAYS` sends every
  connection to a declared host through a relay and never falls back to the
  direct path. `OFF` sends everything direct and contacts nothing.
- What `start` sets off depends on the mode, which matters for when an
  application calls it. In `AUTO` starting contacts nothing: that waits
  until a declared host needs a relay. In `ALWAYS` the relay connection is
  established at `start`, so a broker, a relay and, with telemetry on, the
  public-address lookup service are contacted straight away. In `OFF`
  nothing ever is. What is contacted, and what it is sent, is listed under
  "What the SDK sends, and to whom".
- **Telemetry** is on by default: the SDK reports the outcome of its relay
  connections to the broker. `OpenRungConfig(hosts = ..., telemetry = false)`
  turns it off. Relaying works the same either way.
- `start` returns `false` when the SDK cannot run on the device (its native
  library did not load). The application's networking is then exactly what it
  would be without the SDK.
- Call `start` again to change the configuration, and `stop()` to end the
  relay connection. In an application with several processes, start it in the
  processes that talk to the backends.

The first `start` in a process loads the native library, which takes some
tens of milliseconds. Call it off the main thread if that matters.

### 4. Send the application's traffic through it

With OkHttp, one line on the client the application shares:

```kotlin
val client = OkHttpClient.Builder()
    // ... the application's own configuration ...
    .openRung()
    .build()
```

`openRung()` points the client's HTTPS connections to the declared hosts at
the SDK's proxy, gives that proxy this process's credentials, and reports
TLS handshake failures on new connections to the SDK. Connections to every
other host never reach the SDK's proxy: they resolve with the client's own
`Dns`, follow the device's HTTP proxy setting and fail with the network's
own errors, as in a client with no proxy settings of its own. Apply it last:
it replaces a proxy, proxy selector or proxy authenticator the application
set earlier.

It can be applied at any time, before `start` too. While the SDK is not
started, is in `OFF`, or cannot run on the device, the client connects as
one with no proxy settings of its own does: `OFF` and `stop()` take the SDK
out of the path completely. A connection that is already open keeps the path it
was opened on until the client closes it.

After changing the mode, the client's idle connections can be closed so that
the next requests open new ones on the new path:

```kotlin
client.connectionPool.evictAll()   // not on the main thread
```

This closes idle connections only. A connection with a call in flight stays
open and, over HTTP/2, keeps taking new requests until it falls idle, so one
`evictAll()` does not move everything.

To move everything, the application has to end its calls in flight, by
waiting for them or by cancelling them (`client.dispatcher.cancelAll()`),
and evict once they have let go of their connections. Cancelling does not
wait for that: a cancelled call releases its connection a little later, on
its own thread, so an `evictAll()` straight after `cancelAll()` can still
leave connections behind. Evict again until
`client.connectionPool.connectionCount()` is zero. Whether to wait or to
cancel is the application's decision, and the SDK does neither.

An application that changes the mode at run time should evict the pool off
the main thread: closing a pooled TLS connection writes to the network, so
on the main thread `evictAll()` throws `NetworkOnMainThreadException` where
strict mode is on.
Clients made with `client.newBuilder()` share the pool and the dispatcher.

For another HTTP stack, `OpenRung.proxy` is the endpoint: host, port, user
name and password. The one port speaks HTTP `CONNECT` and SOCKS5, and both
require the credentials. It is there for the life of the process, and
carries everything direct while the SDK is not started. Give it host names,
not addresses the application resolved itself, and call
`OpenRung.reportFailure(host)` when a TLS handshake with a declared host
fails.

### 5. Show the state

```kotlin
OpenRung.state.collect { state ->
    // IDLE, DIRECT, CONNECTING, RELAYED, FAILED
}
```

`FAILED` means no relay could be reached. Direct traffic is unaffected; a
declared host that needs a relay fails until a later attempt succeeds.

The sample app in [`android/sample`](android/sample) is all of the above on
one screen.

## What a developer must know

### Only what goes through the helper is covered

Traffic from a stack that does not use the client the helper was applied to
goes direct, as it does today: a media player with its own HTTP stack, a web
view's own loading, `HttpURLConnection`, push, maps, an advertising or
analytics library. Each of those needs its own handling, through
`OpenRung.proxy`, or stays direct.

Through the helper, only `https` (and `wss`) requests to declared hosts go
to the SDK. Plain `http` requests go direct and are never carried through a
relay. The SDK carries TCP only, so there is no HTTP/3 through it.

For a declared host, the SDK does the name lookup and opens the connection,
so the client's custom `Dns` and the device's own HTTP proxy setting are not
applied to it, and a failure to connect arrives as the proxy's refusal of
`CONNECT` (an `IOException`), not as `UnknownHostException` or
`ConnectException`. Every other connection is left to the platform's default
proxy selector, so the device's proxy setting applies to it as it does in a
client that was given no proxy. A proxy, proxy selector or proxy
authenticator that the application set on the builder itself does not
survive the helper, for any host.

### The SDK never retries, and never sends application data twice

"No answer came back" does not prove the backend received nothing. So a
failing direct connection to a declared host is moved to a relay, invisibly
to the application, in two cases only:

- the direct connection never opened, so nothing was sent; or
- the application had sent exactly one complete TLS ClientHello, without
  early data and with nothing after it, and no byte from the backend had
  reached the application.

In every other case the connection fails with an ordinary network error, and
the *next* connection to that host goes through a relay. This includes any
failure after the backend has started to answer, and every plain-HTTP
request.

**Retrying a failed request is the application's decision.** `openRung()`
adds no retry and does not change `retryOnConnectionFailure`; whatever
OkHttp does there is what the application configured.

### The first request to a blocked host can outlast the default timeouts

When a declared host is first found to be blocked, the connection waits for
the direct attempt to fail and then for a relay connection to be
established. The waits the core applies:

| Wait | Limit |
| --- | --- |
| Opening the direct connection | 5 s |
| First byte from the backend on the direct path, from the application's first byte | 5 s |
| A relay connection being available | 30 s |
| First byte from the backend through a relay | 15 s |

OkHttp's default read timeout is 10 seconds, and it applies both to the
proxy's answer to `CONNECT` and to the TLS handshake that follows. So with
default timeouts the **first request to a blocked host can fail with a
`SocketTimeoutException`** while the relay connection is still being
established. The SDK carries on establishing it, and the next request
succeeds without that wait. Later connections to the host go straight to the
relay until the network changes.

What the helper does about this: nothing that changes the application's
behaviour. It sets no timeout and retries nothing. What an application can
do:

- retry the request, where the request is safe to repeat;
- give the client a read timeout that covers the waits above (the sample app
  uses 45 seconds), and a call timeout that bounds the whole request;
- show `CONNECTING` from the state, so a slow first request has an
  explanation;
- use `ALWAYS` where the application already knows the direct path is
  refused; the relay connection is then established at `start`.

What the application sees when the SDK gives up on a connection: the proxy
answers `CONNECT` with `502` or `504` (OkHttp reports an `IOException`), or
the connection is reset. It is never closed in a way that looks like a
complete response.

### One Go runtime per application

The Go core is packaged by gomobile. An application cannot contain two
gomobile libraries: each ships a native library named `libgojni.so` and the
Java classes `go.Seq` and `go.Universe`, and the build fails on the
duplicates. An application that already embeds a gomobile library cannot add
this SDK as it is packaged today.

### Size

The Go core is about 17 MB of native code per ABI, about 6 MB compressed. An
application distributed as an app bundle delivers one ABI to each device.
The AAR with all four ABIs is about 26 MB.

### What the SDK sends, and to whom

Nothing leaves the device because of the SDK until a relay is first wanted:
in `AUTO` when a declared host needs one, in `ALWAYS` at `start`. From then
on there are four recipients, or three with telemetry off.

- **An OpenRung broker.** Requests to find relays, and to enrol this
  installation with its public key. The key is a P-256 key in the Android
  Keystore; it is generated on first use, never leaves the device, and is
  lost with the application's data. The requests carry the SDK core's
  version and, with telemetry on, the client and session identifiers
  described below. Like any server, the broker sees the address a request
  comes from.
- **A relay.** Connections to declared hosts that need one. A relay sees the
  destination host name and the encrypted traffic.
- **A public-address lookup service, `ipwho.is`, with telemetry on.** Each
  time the engine starts connecting to a relay, it sends one request to this
  third-party service, directly from the device and not through a relay, and
  reads back the device's public address and what the service knows about
  it: country, city and network operator. The request carries nothing but
  itself; the service sees the address it comes from. It is best effort and
  never delays a connection.
- **Two connectivity-check URLs, through the relay.** To confirm that a
  relay connection carries traffic, at connect and periodically while it is
  up, the engine requests `www.gstatic.com/generate_204` and
  `cp.cloudflare.com/generate_204` through it. Those services see the
  relay's address, not the device's.

**Telemetry** goes to the broker: one event for each step in the life of a
relay connection (attempted, succeeded or failed, a relay given up on, a
move to another relay, ended) and a periodic one while it is up. Every event
carries:

- a random client identifier, a session identifier, and the identifier of
  the relay involved. The client identifier is generated when the first
  relay connection is made and kept in the application's private storage, in
  a directory that is not backed up, so an installation is one client
  however often the application starts. It is lost with the application's
  data;
- what the lookup above returned for the session, when it returned
  anything: **the device's public address, country, city, and its network
  operator** (AS number, provider and organization);
- the SDK core's version, the platform (`sdk-android`), the operating system
  and CPU architecture, and the time zone and locale where the process
  environment names them;
- how the step went: the stage and reason of a failure, the transport used,
  and timings and counts (how long the broker request, the connect and the
  session took; how many attempts).

Events carry no destination, no request and nothing about what the
application does. Events the broker has not yet accepted are kept in the
application's private storage, in a directory that is not backed up, and are
uploaded by a later session: after `stop()` and `start` in the same process,
or after the application has been started again. When two processes of one
application run the SDK at the same time, the first keeps its events there
and the other holds its own in memory.

**`telemetry = false` in `OpenRungConfig` turns all of it off.** No event is
recorded, kept or sent, the lookup is not made, no client identifier is
created, and requests to the broker carry no client or session identifier.
A client identifier and unsent events that an earlier start left stay in the
application's storage, unused. The broker, a relay and the connectivity
checks are still contacted, as relaying needs them.

The embedding application owns what it tells its users about this.

The log (`OpenRungConfig.logger`) has the engine's lines, which name relays
and broker endpoints, and one line for each connection that a relay
carries: opened through it, or moved to it after the direct path failed.
No line names a destination. Leave the logger unset in a released
application.

## Repository layout

| Path | What |
| --- | --- |
| `binding/` | Go module: the gomobile surface over `sdkcore`, with its pins |
| `android/sdk/` | The Kotlin library (`org.openrung.sdk`) |
| `android/sample/` | The sample app |
| `scripts/` | The build script and the license gate |

## Building and testing

```bash
(cd binding && go vet ./... && go test -race ./...)
sh scripts/build-android.sh           # Go core for all ABIs, then the AAR
sh scripts/license-gate.sh            # what is linked, and under which license
(cd android && ./gradlew :sdk:testDebugUnitTest :sample:assembleDebug)
(cd android && ./gradlew :sdk:connectedDebugAndroidTest)   # needs a device or emulator
```

While iterating, `OPENRUNG_ANDROID_TARGETS=android/arm64 sh
scripts/build-android.sh core` builds the Go core for one ABI only.

The sample app can be driven from the command line:

```bash
adb shell am start -n org.openrung.sdk.sample/.MainActivity \
    --es hosts 'example.org' --es mode auto --es url 'https://example.org/'
```

## What it links, and why that is checked

Applications under any license embed the SDK, so its build must not contain
GPL-licensed code.

- Released Xray-core imports a GPL-licensed module from its core dial path.
  `binding/go.mod` therefore replaces Xray-core with a tag of
  [openrung/xray-core](https://github.com/openrung/xray-core) that is the
  same release plus one commit removing those imports.
- `scripts/license-gate.sh` fails the build if that directive is missing, if
  any module under `github.com/sagernet/` is linked, if a linked module is in
  neither reviewed list, or if [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)
  does not name a linked module at the version that was linked. It checks
  both the binding's sources and the native libraries as built.

**An application that ships the SDK must carry the notices in
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).**

## License

MPL-2.0; see [`LICENSE`](LICENSE). Copyright OpenRung Foundation. Your
application's own code stays under your license; changes to the SDK's files
are published under MPL-2.0.

Contributions: [`CONTRIBUTING.md`](CONTRIBUTING.md).
