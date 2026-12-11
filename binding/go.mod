module github.com/openrung/openrung-sdk/binding

go 1.26.0

require (
	github.com/openrung/openrung/connectcore v0.18.1
	github.com/openrung/openrung/sdkcore v0.2.4
	golang.org/x/mobile v0.0.0-20261202152028-1141fba19917
)

require (
	github.com/andybalholm/brotli v1.0.6 // indirect
	github.com/apernet/quic-go v0.59.1-0.20260217092621-db4786c77a22 // indirect
	github.com/cloudflare/circl v1.6.3 // indirect
	github.com/gorilla/websocket v1.5.3 // indirect
	github.com/hashicorp/yamux v0.1.2 // indirect
	github.com/juju/ratelimit v1.0.2 // indirect
	github.com/klauspost/compress v1.17.4 // indirect
	github.com/klauspost/cpuid/v2 v2.3.0 // indirect
	github.com/miekg/dns v1.1.72 // indirect
	github.com/openrung/openrung/brokerapi v0.13.0 // indirect
	github.com/openrung/openrung/punchcore v0.2.0 // indirect
	github.com/openrung/openrung/wsscore v0.8.0 // indirect
	github.com/pires/go-proxyproto v0.11.0 // indirect
	github.com/refraction-networking/utls v1.8.3-0.20260301010127-aa6edf4b11af // indirect
	github.com/xtls/reality v0.0.0-20260322125925-9234c772ba8f // indirect
	github.com/xtls/xray-core v1.260327.0 // indirect
	golang.org/x/crypto v0.59.0 // indirect
	golang.org/x/mod v0.43.0 // indirect
	golang.org/x/net v0.63.0 // indirect
	golang.org/x/sync v0.25.0 // indirect
	golang.org/x/sys v0.50.0 // indirect
	golang.org/x/text v0.44.0 // indirect
	golang.org/x/tools v0.53.0 // indirect
	google.golang.org/grpc v1.79.3 // indirect
	google.golang.org/protobuf v1.36.11 // indirect
	lukechampine.com/blake3 v1.4.1 // indirect
)

// sdkcore builds against a fork of Xray-core that is the required release
// plus one commit: the core dial and listen path no longer imports
// github.com/sagernet/sing (GPL-3.0-or-later). A replace directive applies
// only in the main module of a build, so this module repeats sdkcore's line.
// scripts/license-gate.sh fails the build if it is missing.
replace github.com/xtls/xray-core => github.com/openrung/xray-core v1.260327.0-openrung.1
