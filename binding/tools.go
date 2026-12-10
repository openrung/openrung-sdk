// SPDX-License-Identifier: MPL-2.0

//go:build tools

// This file pins golang.org/x/mobile in go.mod and go.sum. The build script
// installs gomobile and gobind from that version, and the code gomobile
// generates imports the bind package from it.
package binding

import (
	_ "golang.org/x/mobile/bind"
	_ "golang.org/x/mobile/cmd/gobind"
	_ "golang.org/x/mobile/cmd/gomobile"
)
