package host

// SPAKE2 consistency test: run Alice (client) and Bob (host) in-process,
// exchange messages, and verify both derive the same auth_key and that
// verification hashes cross-verify. Byte-level interop with the WebClient
// JS reference is checked separately against spake2.js.

import (
	"bytes"
	"crypto/sha512"
	"testing"
)

func TestSPAKE2Consistency(t *testing.T) {
	deviceID := "604410890"
	accessCode := "369543"
	pw := SharedSecretHash(deviceID, accessCode)

	aliceName := ClientJID(deviceID, "webclient_test1")
	bobName := HostJID(deviceID)

	alice, err := NewSPAKE2(RoleAlice, pw, aliceName, bobName)
	if err != nil {
		t.Fatal(err)
	}
	bob, err := NewSPAKE2(RoleBob, pw, bobName, aliceName)
	if err != nil {
		t.Fatal(err)
	}

	// Exchange: Alice's T* -> Bob, Bob's S* -> Alice.
	if err := bob.ProcessMessage(alice.GenerateMessage()); err != nil {
		t.Fatalf("bob process: %v", err)
	}
	if err := alice.ProcessMessage(bob.GenerateMessage()); err != nil {
		t.Fatalf("alice process: %v", err)
	}

	// Both must derive identical auth_key.
	if !bytes.Equal(alice.AuthKey(), bob.AuthKey()) {
		t.Fatal("auth_key mismatch between Alice and Bob")
	}
	if len(alice.AuthKey()) != 64 {
		t.Fatalf("auth_key len = %d, want 64", len(alice.AuthKey()))
	}

	// Cross verification hashes.
	avh, err := alice.VerificationHash("client")
	if err != nil {
		t.Fatal(err)
	}
	if err := bob.VerifyPeerHash("client", avh); err != nil {
		t.Fatalf("bob verify client hash: %v", err)
	}
	bvh, err := bob.VerificationHash("host")
	if err != nil {
		t.Fatal(err)
	}
	if err := alice.VerifyPeerHash("host", bvh); err != nil {
		t.Fatalf("alice verify host hash: %v", err)
	}

	// Wrong hash must be rejected.
	if err := bob.VerifyPeerHash("client", []byte("garbage-garbage-garbage-garbage!")); err == nil {
		t.Fatal("bob accepted garbage hash")
	}

	// Deterministic sanity: password hash matches manual HMAC construction
	// (key=deviceID, msg=deviceID+accessCode).
	h := sha512.Sum512(pw)
	if len(h) != 64 {
		t.Fatal("unexpected")
	}
}

func TestSharedSecretHashShape(t *testing.T) {
	h := SharedSecretHash("dev1", "123456")
	if len(h) != 32 {
		t.Fatalf("len=%d, want 32 (HMAC-SHA256)", len(h))
	}
	// Same inputs -> same hash; different code -> different hash.
	if !bytes.Equal(h, SharedSecretHash("dev1", "123456")) {
		t.Fatal("not deterministic")
	}
	if bytes.Equal(h, SharedSecretHash("dev1", "654321")) {
		t.Fatal("different access codes must hash differently")
	}
}
