// SPDX-License-Identifier: MPL-2.0

package binding

import (
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/openrung/openrung/connectcore"
)

// These tests never leave the machine: in "auto" nothing contacts a broker
// until a declared host needs a relay, and none is ever requested here.

type fakeHost struct {
	mu     sync.Mutex
	states []string
	wake   chan struct{}
}

func newFakeHost() *fakeHost { return &fakeHost{wake: make(chan struct{}, 16)} }

func (h *fakeHost) PublicKey() ([]byte, error)  { return nil, errors.New("no key in this test") }
func (h *fakeHost) Sign([]byte) ([]byte, error) { return nil, errors.New("no key in this test") }
func (h *fakeHost) OnLog(string)                {}
func (h *fakeHost) OnState(state string) {
	h.mu.Lock()
	h.states = append(h.states, state)
	h.mu.Unlock()
	h.wake <- struct{}{}
}

func (h *fakeHost) waitFor(t *testing.T, want ...string) {
	t.Helper()
	deadline := time.After(5 * time.Second)
	for {
		h.mu.Lock()
		got := append([]string(nil), h.states...)
		h.mu.Unlock()
		if reflect.DeepEqual(got, want) {
			return
		}
		select {
		case <-h.wake:
		case <-deadline:
			t.Fatalf("states = %v, want %v", got, want)
		}
	}
}

func sharedSDK(t *testing.T) *SDK {
	t.Helper()
	sdk, err := Shared()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(sdk.Stop)
	return sdk
}

func proxyURL(sdk *SDK, credentials bool) *url.URL {
	u := &url.URL{Scheme: "http", Host: net.JoinHostPort(sdk.ProxyHost(), fmt.Sprint(sdk.ProxyPort()))}
	if credentials {
		u.User = url.UserPassword(sdk.ProxyUsername(), sdk.ProxyPassword())
	}
	return u
}

// fetch requests an HTTPS backend through the SDK's proxy.
func fetch(sdk *SDK, backend *httptest.Server, credentials bool) (string, error) {
	client := &http.Client{
		Timeout: 10 * time.Second,
		Transport: &http.Transport{
			Proxy:           http.ProxyURL(proxyURL(sdk, credentials)),
			TLSClientConfig: &tls.Config{RootCAs: backend.Client().Transport.(*http.Transport).TLSClientConfig.RootCAs},
		},
	}
	defer client.CloseIdleConnections()
	response, err := client.Get(backend.URL)
	if err != nil {
		return "", err
	}
	defer response.Body.Close()
	body, err := io.ReadAll(response.Body)
	return string(body), err
}

func newBackend(t *testing.T) *httptest.Server {
	t.Helper()
	backend := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = io.WriteString(w, "backend")
	}))
	t.Cleanup(backend.Close)
	return backend
}

func TestSharedIsOneInstance(t *testing.T) {
	first := sharedSDK(t)
	second := sharedSDK(t)
	if first != second {
		t.Fatal("Shared returned two instances")
	}
	if first.ProxyHost() != "127.0.0.1" || first.ProxyPort() == 0 ||
		first.ProxyUsername() == "" || first.ProxyPassword() == "" {
		t.Fatalf("incomplete proxy endpoint: %s:%d", first.ProxyHost(), first.ProxyPort())
	}
}

func TestProxyCarriesDirectTrafficWithoutStart(t *testing.T) {
	sdk := sharedSDK(t)
	if state := sdk.State(); state != "idle" {
		t.Fatalf("state before Start = %q, want idle", state)
	}
	body, err := fetch(sdk, newBackend(t), true)
	if err != nil || body != "backend" {
		t.Fatalf("fetch through the proxy before Start: body=%q err=%v", body, err)
	}
}

func TestProxyRefusesAClientWithoutCredentials(t *testing.T) {
	sdk := sharedSDK(t)
	_, err := fetch(sdk, newBackend(t), false)
	if err == nil || !strings.Contains(err.Error(), "Proxy Authentication Required") {
		t.Fatalf("fetch without credentials: err=%v, want 407", err)
	}
}

func TestStartReportsStatesAndStopReturnsToIdle(t *testing.T) {
	sdk := sharedSDK(t)
	host := newFakeHost()
	config := &Config{Hosts: "api.example.org\n*.cdn.example.org\n", Mode: "auto", StateDir: t.TempDir()}
	if err := sdk.Start(config, host); err != nil {
		t.Fatal(err)
	}
	sdk.UpdateNetworkState(true, "network-1")
	host.waitFor(t, "direct")
	if state := sdk.State(); state != "direct" {
		t.Fatalf("State() = %q, want direct", state)
	}

	// An undeclared host still goes direct once the SDK is started.
	body, err := fetch(sdk, newBackend(t), true)
	if err != nil || body != "backend" {
		t.Fatalf("fetch of an undeclared host: body=%q err=%v", body, err)
	}

	sdk.Stop()
	host.waitFor(t, "direct", "idle")
}

func TestOffModeNeedsNoHosts(t *testing.T) {
	sdk := sharedSDK(t)
	host := newFakeHost()
	if err := sdk.Start(&Config{Mode: "off"}, host); err != nil {
		t.Fatal(err)
	}
	host.waitFor(t, "direct")
}

func TestStartRefusesABadConfiguration(t *testing.T) {
	sdk := sharedSDK(t)
	host := newFakeHost()
	for name, config := range map[string]*Config{
		"no hosts in auto":    {Mode: "auto"},
		"no hosts by default": {},
		"unknown mode":        {Hosts: "api.example.org", Mode: "sometimes"},
		"an address":          {Hosts: "192.0.2.1"},
		"a URL":               {Hosts: "https://api.example.org/"},
		"a whole TLD":         {Hosts: "*.org"},
	} {
		if err := sdk.Start(config, host); err == nil {
			t.Errorf("%s: Start succeeded", name)
		}
	}
	if err := sdk.Start(nil, host); err == nil {
		t.Error("nil configuration: Start succeeded")
	}
	if err := sdk.Start(&Config{Mode: "off"}, nil); err == nil {
		t.Error("nil host: Start succeeded")
	}
	if state := sdk.State(); state != "idle" {
		t.Fatalf("state after refused starts = %q, want idle", state)
	}
}

// The whole configuration reaches the core, the telemetry switch included: a
// field this function dropped would leave the application's choice unapplied
// without any error.
func TestTheWholeConfigurationReachesTheCore(t *testing.T) {
	host := newFakeHost()
	config := &Config{
		Hosts:            "api.example.org\n*.cdn.example.org",
		Mode:             "always",
		BrokerURL:        "https://broker.example",
		StateDir:         "/state",
		DisableTelemetry: true,
	}
	core := coreConfig(config, host)
	if want := []string{"api.example.org", "*.cdn.example.org"}; !reflect.DeepEqual(core.Hosts, want) {
		t.Errorf("Hosts = %q, want %q", core.Hosts, want)
	}
	if core.Mode != "always" || core.BrokerURL != "https://broker.example" || core.StateDir != "/state" {
		t.Errorf("Mode, BrokerURL, StateDir = %q, %q, %q", core.Mode, core.BrokerURL, core.StateDir)
	}
	if !core.DisableTelemetry {
		t.Error("DisableTelemetry did not reach the core")
	}
	if core.Key != connectcore.InstallationKey(host) {
		t.Error("the installation key is not the host")
	}
	core.OnState("relayed")
	host.waitFor(t, "relayed")

	// Telemetry stays on unless it is turned off.
	if coreConfig(&Config{Hosts: "api.example.org"}, host).DisableTelemetry {
		t.Error("telemetry is off by default")
	}
}

func TestSplitHosts(t *testing.T) {
	got := splitHosts(" api.example.org \n\n*.cdn.example.org\r\n")
	want := []string{"api.example.org", "*.cdn.example.org"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("splitHosts = %q, want %q", got, want)
	}
}

func TestCoreVersion(t *testing.T) {
	if CoreVersion() == "" {
		t.Fatal("no core version")
	}
}
