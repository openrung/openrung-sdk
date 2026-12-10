// SPDX-License-Identifier: MPL-2.0

// Package binding is the gomobile surface of the OpenRung SDK core
// (github.com/openrung/openrung/sdkcore). It is what the Kotlin and Swift
// wrappers call; applications use the wrappers, never this package.
//
// It adds no behaviour. Routing, the replay rule and the relay connection all
// live in sdkcore; this package only reshapes that surface into the types
// gomobile can carry across the language boundary: strings, numbers, byte
// slices, one struct and one interface.
package binding

import (
	"errors"
	"strings"
	"sync"

	"github.com/openrung/openrung/connectcore"
	"github.com/openrung/openrung/sdkcore"
)

// Host is what the platform wrapper supplies: the installation's identity key
// and the two callbacks. Every method may be called from any goroutine, and
// several at once.
type Host interface {
	// PublicKey returns the DER SubjectPublicKeyInfo of the installation's
	// P-256 public key. The key lives in the platform's key store (the
	// Android Keystore, the iOS Keychain) and never leaves it.
	PublicKey() ([]byte, error)
	// Sign returns the raw 64-byte r‖s ECDSA signature over digest, which is
	// already a SHA-256 digest.
	Sign(digest []byte) ([]byte, error)
	// OnState receives every state change, in order: "idle", "direct",
	// "connecting", "relayed" or "failed".
	OnState(state string)
	// OnLog receives the connection engine's log lines. They name relays and
	// broker endpoints, never the destinations of the application's traffic.
	OnLog(line string)
}

// The Host is handed to the engine as its installation key as it is.
var _ connectcore.InstallationKey = Host(nil)

// Config is what Start needs.
type Config struct {
	// Hosts are the application's own backends, one per line: exact
	// hostnames, or "*.suffix" for every name below a suffix.
	Hosts string
	// Mode is "auto", "always" or "off". Empty means "auto".
	Mode string
	// BrokerURL overrides the broker used for relay discovery. Empty uses the
	// built-in endpoints.
	BrokerURL string
	// StateDir is a private directory for what the SDK keeps between runs.
	StateDir string
	// DisableTelemetry turns off the connection-outcome telemetry and the
	// public-address lookup that labels it. Telemetry is on by default.
	DisableTelemetry bool
}

// SDK is the process's SDK instance.
type SDK struct {
	core *sdkcore.SDK
}

var (
	sharedMu sync.Mutex
	shared   *SDK
)

// Shared returns the process's one SDK, creating it on the first call. That
// binds the loopback proxy, which carries direct traffic from then on and for
// the life of the process, whether or not the SDK is ever started.
func Shared() (*SDK, error) {
	sharedMu.Lock()
	defer sharedMu.Unlock()
	if shared == nil {
		core, err := sdkcore.New()
		if err != nil {
			return nil, err
		}
		shared = &SDK{core: core}
	}
	return shared, nil
}

// CoreVersion is the version of the SDK core this binding was built from.
func CoreVersion() string { return sdkcore.Version() }

// ProxyHost is the loopback address the proxy listens on.
func (s *SDK) ProxyHost() string { return s.core.Proxy().Host }

// ProxyPort is the proxy's port. It speaks HTTP CONNECT and SOCKS5.
func (s *SDK) ProxyPort() int { return s.core.Proxy().Port }

// ProxyUsername is the user name this process's proxy requires.
func (s *SDK) ProxyUsername() string { return s.core.Proxy().Username }

// ProxyPassword is the password this process's proxy requires.
func (s *SDK) ProxyPassword() string { return s.core.Proxy().Password }

// Start applies a configuration. Starting a started SDK replaces it.
func (s *SDK) Start(config *Config, host Host) error {
	if config == nil {
		return errors.New("no configuration")
	}
	if host == nil {
		return errors.New("no host")
	}
	return s.core.Start(coreConfig(config, host))
}

func coreConfig(config *Config, host Host) sdkcore.Config {
	return sdkcore.Config{
		Hosts:            splitHosts(config.Hosts),
		Mode:             sdkcore.Mode(config.Mode),
		BrokerURL:        config.BrokerURL,
		Key:              host,
		StateDir:         config.StateDir,
		DisableTelemetry: config.DisableTelemetry,
		OnState:          func(state sdkcore.State) { host.OnState(string(state)) },
		Log:              host.OnLog,
	}
}

// Stop ends the relay connection and forgets the configuration. The proxy
// stays up and carries everything direct.
func (s *SDK) Stop() { s.core.Stop() }

// State is the current state, as OnState reports it.
func (s *SDK) State() string { return string(s.core.State()) }

// ReportFailure tells the SDK that a connection to host failed in a way the
// proxy cannot see, such as a certificate that does not belong to the host.
func (s *SDK) ReportFailure(host string) { s.core.ReportFailure(host) }

// UpdateNetworkState passes on one platform observation of the device's
// network. The first one after Start is the baseline; a later one that
// differs starts a new network epoch. fingerprint only has to differ between
// networks.
func (s *SDK) UpdateNetworkState(up bool, fingerprint string) {
	s.core.UpdateNetworkState(sdkcore.NetworkState{Up: up, Fingerprint: fingerprint})
}

func splitHosts(lines string) []string {
	var hosts []string
	for _, line := range strings.Split(lines, "\n") {
		if host := strings.TrimSpace(line); host != "" {
			hosts = append(hosts, host)
		}
	}
	return hosts
}
