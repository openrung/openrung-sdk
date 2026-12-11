# Third-Party Notices

The OpenRung SDK is distributed with, and links, the third-party components
listed below. This file reproduces the copyright notices and license
information those components require to be carried when they are
distributed.

**An application that ships the SDK distributes these components too, and
must surface these notices** the way it surfaces its other open-source
notices.

The SDK is built so that **no GPL-licensed component is part of it**.
`scripts/license-gate.sh` runs in CI and fails if a build links any module
under `github.com/sagernet/`, any module that is in neither reviewed list
(`linked-modules.txt` in the pinned `sdkcore`, and
[`binding/extra-modules.txt`](binding/extra-modules.txt)), or any module whose
version is not the one named in this file.

## 1. What the Android AAR contains

| Part | License |
| --- | --- |
| The Kotlin wrapper (`org.openrung.sdk`) | MPL-2.0, this repository |
| The Java binding gomobile generates (`org.openrung.sdk.binding`) and gomobile's support classes (`go.*`) | MPL-2.0 (generated from this repository) and BSD-3-Clause (`golang.org/x/mobile`) |
| The Go core, one native library per ABI (`libgojni.so`) | The linked set in section 2 |

The AAR does **not** contain the libraries the wrapper is compiled against;
an application supplies them, in the versions it already uses:

- Kotlin standard library and `kotlinx-coroutines-core` — Apache-2.0,
  Copyright JetBrains s.r.o. and contributors.
- OkHttp (only for the OkHttp helper) — Apache-2.0, Copyright Square, Inc.

### What the iOS package contains

| Part | License |
| --- | --- |
| The Swift wrapper (module `OpenRung`) | MPL-2.0, this repository |
| The Objective-C binding gomobile generates, inside `OpenRungCore.xcframework` | MPL-2.0 (generated from this repository) and BSD-3-Clause (`golang.org/x/mobile`) |
| The Go core, one static library per slice of `OpenRungCore.xcframework`, linked into the application | The linked set in section 2 |

The Swift wrapper uses only frameworks of the system.

## 2. What the Go core links

This is the complete set of modules linked into the Go core, as the Go
linker records it in each native library (`go version -m libgojni.so`; the
same lines are in the iOS static libraries), at the versions in
[`binding/go.mod`](binding/go.mod). It is the same on all four Android ABIs
and in every slice of the iOS XCFramework.

### 2.1 MPL-2.0 — notice and source pointer

- **OpenRung shared modules** — Copyright OpenRung Foundation. Source:
  https://github.com/openrung/openrung, at the module tag
  (`<module>/vX.Y.Z`) for each version:
  - `github.com/openrung/openrung/sdkcore` v0.2.3
  - `github.com/openrung/openrung/connectcore` v0.18.1
  - `github.com/openrung/openrung/brokerapi` v0.13.0
  - `github.com/openrung/openrung/wsscore` v0.8.0
  - `github.com/openrung/openrung/punchcore` v0.2.0
- **Xray-core, modified** — `github.com/xtls/xray-core` v1.260327.0
  (release v26.3.27). Copyright the Xray-core authors.
  - **Modification:** the build uses the fork
    `github.com/openrung/xray-core` v1.260327.0-openrung.1, which is that
    release plus one commit. The commit changes three files
    (`transport/internet/system_dialer.go`,
    `transport/internet/system_listener.go` and
    `app/proxyman/outbound/uot.go`) so that the core dial and listen path no
    longer imports `github.com/sagernet/sing`: the socket control callback
    type is declared locally, and the outbound handler's UDP-over-TCP helper
    is disabled. Those files remain under MPL-2.0.
  - **Source for the exact version (MPL-2.0 §3.2):**
    https://github.com/openrung/xray-core/tree/v1.260327.0-openrung.1
  - **License text:** https://github.com/XTLS/Xray-core/blob/main/LICENSE
- **REALITY** —
  `github.com/xtls/reality` v0.0.0-20260322125925-9234c772ba8f.
  Copyright (c) 2023 RPRX; it is a
  modified copy of Go's `crypto/tls`, Copyright (c) 2009 The Go Authors
  (BSD-3-Clause, the module's `LICENSE-Go`). Source and license:
  https://github.com/XTLS/REALITY
- **yamux** — `github.com/hashicorp/yamux` v0.1.2. Copyright (c) 2014
  HashiCorp, Inc. Source and license:
  https://github.com/hashicorp/yamux/tree/v0.1.2

The MPL-2.0 text is [`LICENSE`](LICENSE) in this repository.

### 2.2 LGPL-3.0 with a linking exception

- **ratelimit** — `github.com/juju/ratelimit` v1.0.2 (used by REALITY).
  Copyright (C) 2015 Canonical Ltd. Licensed under the GNU Lesser General
  Public License version 3, with this exception from the module's `LICENSE`:

  > As a special exception to the GNU Lesser General Public License version 3
  > ("LGPL3"), the copyright holders of this Library give you permission to
  > convey to a third party a Combined Work that links statically or
  > dynamically to this Library without providing any Minimal Corresponding
  > Source or Minimal Application Code as set out in 4d or providing the
  > installation information set out in section 4e, provided that you comply
  > with the other provisions of LGPL3 and provided that you meet, for the
  > Application the terms and conditions of the license(s) which apply to the
  > Application.

  The library is used unmodified. Source and full license text:
  https://github.com/juju/ratelimit/tree/v1.0.2 ; LGPL-3.0 text:
  https://www.gnu.org/licenses/lgpl-3.0.txt (it incorporates the GPL-3.0
  text: https://www.gnu.org/licenses/gpl-3.0.txt).

### 2.3 Permissive components (attribution required on distribution)

**BSD-3-Clause** (text: Appendix A)

- uTLS,
  `github.com/refraction-networking/utls` v1.8.3-0.20260301010127-aa6edf4b11af
  — Copyright (c) 2009 The Go Authors
- `github.com/cloudflare/circl` v1.6.3 — Copyright (c) 2019 Cloudflare;
  portions Copyright (c) 2009 The Go Authors
- `github.com/miekg/dns` v1.1.72 — Copyright (c) 2009 The Go Authors;
  extensions Copyright (c) 2011 Miek Gieben
- `github.com/klauspost/compress` v1.17.4 — Copyright (c) 2012 The Go
  Authors; Copyright (c) 2019 Klaus Post. Parts of the module are under
  Apache-2.0 and MIT (see its `LICENSE`).
- `google.golang.org/protobuf` v1.36.11 — Copyright (c) 2018 The Go Authors
- `golang.org/x/crypto` v0.59.0 — Copyright 2009 The Go Authors
- `golang.org/x/net` v0.63.0 — Copyright 2009 The Go Authors
- `golang.org/x/sys` v0.50.0 — Copyright 2009 The Go Authors
- `golang.org/x/text` v0.44.0 — Copyright 2009 The Go Authors
- `golang.org/x/mobile` v0.0.0-20261202152028-1141fba19917 (the gomobile
  binding support, in the native library and as the `go.*` Java classes) —
  Copyright 2009 The Go Authors
- The Go standard library and runtime — Copyright 2009 The Go Authors

**BSD-2-Clause**

- `github.com/gorilla/websocket` v1.5.3 — Copyright (c) 2013 The Gorilla
  WebSocket Authors. License text:
  https://github.com/gorilla/websocket/blob/v1.5.3/LICENSE

**MIT** (text: Appendix A)

- `github.com/andybalholm/brotli` v1.0.6 — Copyright (c) 2009, 2010,
  2013-2016 by the Brotli Authors
- `github.com/apernet/quic-go` v0.59.1-0.20260217092621-db4786c77a22 —
  Copyright (c) 2016 the quic-go authors & Google, Inc.
- `github.com/klauspost/cpuid/v2` v2.3.0 — Copyright (c) 2015 Klaus Post
- `lukechampine.com/blake3` v1.4.1 — Copyright (c) 2020 Luke Champine

**Apache-2.0** (text: https://www.apache.org/licenses/LICENSE-2.0)

- `github.com/pires/go-proxyproto` v0.11.0 — the go-proxyproto authors (the
  module states no copyright line)
- `google.golang.org/grpc` v1.79.3 — Copyright 2014 gRPC authors

OpenRung is **not affiliated with or endorsed by** Xray-core or its authors;
the names are used only descriptively.

## 3. Not distributed

Used to build and test, and not part of the AAR: the Gradle wrapper in
`android/` (Apache-2.0, Copyright the Gradle authors), the Android Gradle
Plugin and the Kotlin compiler, JUnit, MockWebServer and the AndroidX test
libraries.

---

## Appendix A — Standard short-form license texts

### The MIT License (MIT)

```
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### BSD 3-Clause License

```
Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.
3. Neither the name of the copyright holder nor the names of its contributors
   may be used to endorse or promote products derived from this software
   without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```
