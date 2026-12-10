# Contributing to the OpenRung SDK

Thanks for your interest in contributing.

## License of contributions

This repository is licensed under the **Mozilla Public License 2.0**
(MPL-2.0); see [`LICENSE`](LICENSE). Applications under any license embed the
SDK, which is why it is not under the GPL like the OpenRung applications.

By submitting a contribution, you agree that it is licensed under MPL-2.0
(inbound = outbound).

Do not bring code here from a GPL-licensed project, the OpenRung applications
included. Code of the OpenRung Foundation's own that is published under the
GPL elsewhere comes here only when the Foundation relicenses it on purpose,
and the file's header says so.

## Developer Certificate of Origin (DCO)

We use the [Developer Certificate of Origin](https://developercertificate.org/)
to certify that you wrote, or otherwise have the right to submit, the code you
contribute. Sign off every commit:

```sh
git commit -s -m "your message"
```

This adds a `Signed-off-by: Your Name <you@example.com>` trailer, which certifies
the DCO (reproduced below). Pull requests whose commits are not signed off will
be asked to amend.

<details>
<summary>Developer Certificate of Origin 1.1 (full text)</summary>

```
By making a contribution to this project, I certify that:

(a) The contribution was created in whole or in part by me and I have the right
    to submit it under the open source license indicated in the file; or

(b) The contribution is based upon previous work that, to the best of my
    knowledge, is covered under an appropriate open source license and I have
    the right under that license to submit that work with modifications,
    whether created in whole or in part by me, under the same open source
    license (unless I am permitted to submit under a different license), as
    indicated in the file; or

(c) The contribution was provided directly to me by some other person who
    certified (a), (b) or (c) and I have not modified it.

(d) I understand and agree that this project and the contribution are public and
    that a record of the contribution (including all personal information I
    submit with it, including my sign-off) is maintained indefinitely and may be
    redistributed consistent with this project or the open source license(s)
    involved.
```
</details>

## License headers

Every first-party source file carries an SPDX header:

- Go, Kotlin, Gradle scripts: `// SPDX-License-Identifier: MPL-2.0`
- Shell, YAML, TOML, properties: `# SPDX-License-Identifier: MPL-2.0`
- XML: `<!-- SPDX-License-Identifier: MPL-2.0 -->`

## Third-party dependencies

The SDK is linked into other people's applications, so what it links is
checked, not assumed.

- A Go module linked into the SDK must have a license that allows embedding
  in an application under any license: permissive, MPL-2.0, or LGPL with an
  exception that covers static linking. Nothing GPL may be linked at all.
- `scripts/license-gate.sh` enforces this in CI. A new module needs a line in
  [`binding/extra-modules.txt`](binding/extra-modules.txt) (or in the reviewed
  list of the `sdkcore` version this repository pins) **and** an entry, with
  its version, in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
- A version change of a linked module needs the same file updated; the gate
  compares them.
- Do not add a dependency to the Kotlin library lightly: every one becomes a
  dependency of every application that embeds the SDK.

## What does not belong in this repository

This repository is public, and the software exists for people on networks
that block it. Describe how things work, not what was observed: no
reachability measurements, no notes on how a particular network behaves, no
list of what is or is not blocked where, in code, comments, commit messages,
issues or pull requests. See [`AGENTS.md`](AGENTS.md).

Behaviour changes (routing, when a relay is used, what is retried) belong in
the SDK core, [`sdkcore`](https://github.com/openrung/openrung/tree/main/sdkcore).
The wrappers here stay thin.

## Checks

See the validation table in [`AGENTS.md`](AGENTS.md).
