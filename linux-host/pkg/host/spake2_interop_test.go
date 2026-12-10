package host

// Cross-language SPAKE2 interop: Go Bob (host) vs WebClient's own JS
// implementation running as Alice (client) in a node subprocess.
// Requires node + WebClient/node_modules/@noble/curves (installed earlier).

import (
	"bufio"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

const (
	tDeviceID   = "604410890"
	tAccessCode = "369543"
	tClientJID  = "604410890@quickdesk.local/chromoting_ftl_webclient_test1"
	tHostJID    = "604410890@quickdesk.local/chromoting_ftl_quickdesk_host"
)

func TestSPAKE2InteropWithJS(t *testing.T) {
	script, err := filepath.Abs("test/spake2_js_ref.mjs")
	if err != nil {
		t.Skip("no script")
	}
	if _, err := os.Stat(script); err != nil {
		t.Skip("js driver missing")
	}

	pw := SharedSecretHash(tDeviceID, tAccessCode)
	bob, err := NewSPAKE2(RoleBob, pw, tHostJID, tClientJID)
	if err != nil {
		t.Fatal(err)
	}
	// Host sends S* in session-accept; its own verification-hash can only be
	// computed AFTER processing the client's T* (needs auth_key), so the
	// accept carries S* first and the hash goes out in a later session-info.
	// The JS reference tolerates a missing vhash (spake2.js:467).
	hostS := b64encode(bob.GenerateMessage())

	cmd := exec.Command("node", script, tDeviceID, tAccessCode, tClientJID, tHostJID)
	stdin, _ := cmd.StdinPipe()
	stdout, _ := cmd.StdoutPipe()
	if err := cmd.Start(); err != nil {
		t.Skipf("node unavailable: %v", err)
	}
	// Host vhash cannot be sent yet (needs auth_key from client T*); JS
	// tolerates an empty one (spake2.js:467).
	_, _ = stdin.Write([]byte(hostS + "\n\n"))
	_ = stdin.Close()

	scanner := bufio.NewScanner(stdout)
	var lines []string
	for scanner.Scan() && len(lines) < 3 {
		lines = append(lines, strings.TrimSpace(scanner.Text()))
	}
	_ = cmd.Wait()

	if len(lines) < 3 || strings.HasPrefix(lines[0], "REJECTED") {
		t.Fatalf("JS side failed: %v", lines)
	}
	clientT, clientVhashB64, jsAuthKey := lines[0], lines[1], lines[2]

	// Go Bob processes JS Alice's T* and verifies her hash.
	clientTBytes, err := b64decode(clientT)
	if err != nil {
		t.Fatalf("bad T* b64: %v", err)
	}
	if err := bob.ProcessMessage(clientTBytes); err != nil {
		t.Fatalf("bob process JS message: %v", err)
	}
	got, err := b64decode(clientVhashB64)
	if err != nil {
		t.Fatalf("bad vhash b64: %v", err)
	}
	if err := bob.VerifyPeerHash("client", got); err != nil {
		t.Fatalf("hash verification: %v", err)
	}

	// auth_key must match byte-for-byte across implementations.
	if strings.ToLower(jsAuthKey) != strings.ToLower(strings.TrimLeft(sprintf64(bob.AuthKey()), "0")) {
		t.Fatalf("auth_key mismatch:\n go=%x\n js=%s", bob.AuthKey(), jsAuthKey)
	}
	t.Logf("INTEROP OK: auth_key=%x", bob.AuthKey())
}

func sprintf64(b []byte) string {
	return strings.ToLower(hexEncode(b))
}

func hexEncode(b []byte) string {
	const digits = "0123456789abcdef"
	out := make([]byte, len(b)*2)
	for i, v := range b {
		out[2*i] = digits[v>>4]
		out[2*i+1] = digits[v&0x0f]
	}
	return string(out)
}
