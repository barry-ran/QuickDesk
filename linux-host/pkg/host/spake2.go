package host

// SPAKE2 (BoringSSL spake25519 variant, edwards25519 group) compatible with
// Chromium remoting spake2_authenticator.cc as implemented by WebClient
// js/auth/spake2.js. Host role = BOB.
//
// Byte-level contract (see WebClient/js/auth/spake2.js + auth-util.js):
//   password   = HMAC-SHA256(key=UTF8(device_id), msg=UTF8(device_id+access_code))
//   scalar     = LE(SHA512(password)) mod l            (SetUniformBytes)
//   msg(T*)    = (8x)G + w*M   (Alice/client, uses M)
//   msg(S*)    = (8y)G + w*N   (Bob/host,   uses N)
//   K          = (8y)*(T - w*N)   (host side)
//   auth_key   = SHA512( u64LE|alice_name || u64LE|bob_name || u64LE(32)|T* ||
//                        u64LE(32)|S* || u64LE(32)|K || u64LE(64)|SHA512(password) )
//   vhash      = HMAC-SHA256(key=auth_key, msg = "host"|"client" || u32BE|local_id || u32BE|remote_id)

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/binary"
	"errors"
	"fmt"

	"filippo.io/edwards25519"
)

// BoringSSL spake25519 M/N points (32-byte compressed ed25519 encodings).
var (
	pointM = mustPoint("5ada7e4bf6ddd9adb6626d32131c6b5c51a1e347a3478f53cfcf441b88eed12e")
	pointN = mustPoint("10e3df0ae37d8e7a99b5fe74b44672103dbddcbd06af680d71329a11693bc778")
)

func mustPoint(hexStr string) *edwards25519.Point {
	p, err := new(edwards25519.Point).SetBytes(mustBytes(hexStr))
	if err != nil {
		panic("spake2: bad constant point: " + err.Error())
	}
	return p
}

func mustBytes(hexStr string) []byte {
	b := make([]byte, len(hexStr)/2)
	for i := 0; i < len(b); i++ {
		b[i] = hexVal(hexStr[2*i])<<4 | hexVal(hexStr[2*i+1])
	}
	return b
}

func hexVal(c byte) byte {
	switch {
	case c >= '0' && c <= '9':
		return c - '0'
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10
	}
	panic("bad hex")
}

// SharedSecretHash: HMAC-SHA256(device_id, device_id+access_code), per
// Chromium auth_util.cc GetSharedSecretHash.
func SharedSecretHash(deviceID, accessCode string) []byte {
	mac := hmac.New(sha256.New, []byte(deviceID))
	mac.Write([]byte(deviceID + accessCode))
	return mac.Sum(nil)
}

// SPAKE2 holds one party's handshake state. Role is fixed at construction:
// host uses RoleBob, client uses RoleAlice.
type SPAKE2 struct {
	isBob      bool
	password   []byte // 32-byte shared secret hash
	scalar     *edwards25519.Scalar
	priv       *edwards25519.Scalar // random per-session scalar (x for Alice, y for Bob)
	localMsg   []byte // 32-byte compressed point (T* for Alice, S* for Bob)
	remoteMsg  []byte
	pwHash     []byte // SHA512(password), 64 bytes, transcript tail
	localName  string // JID
	remoteName string // JID
	authKey    []byte // set after ProcessMessage
}

const (
	RoleAlice = false // client
	RoleBob   = true  // host
)

func NewSPAKE2(isBob bool, password []byte, localName, remoteName string) (*SPAKE2, error) {
	s := &SPAKE2{
		isBob:     isBob,
		password:  password,
		localName: localName,
		remoteName: remoteName,
	}
	// pwHash = SHA512(password)
	h := sha512.Sum512(password)
	s.pwHash = h[:]

	// password_scalar = LE(pwHash) mod l
	sc, err := new(edwards25519.Scalar).SetUniformBytes(s.pwHash)
	if err != nil {
		return nil, err
	}
	s.scalar = sc

	// random 64-byte scalar reduced mod l (private key x / y)
	seed := make([]byte, 64)
	if _, err := rand.Read(seed); err != nil {
		return nil, err
	}
	priv, err := new(edwards25519.Scalar).SetUniformBytes(seed)
	if err != nil {
		return nil, err
	}
	s.priv = priv

	// T* = (8x)G + w*M  (Alice)   |   S* = (8y)G + w*N  (Bob)
	// Cofactor 8 applies ONLY to the base point (the JS applies
	// multiplyWithCofactor to (x)*G before adding w*M/N — spake2.js:173-195);
	// applying it to the sum would scale the blind term too and break K.
	base := new(edwards25519.Point).ScalarBaseMult(priv)
	base = base.MultByCofactor(base)
	blind := pointM
	if isBob {
		blind = pointN
	}
	wm := new(edwards25519.Point).ScalarMult(sc, blind)
	pt := base.Add(base, wm)
	s.localMsg = pt.Bytes()
	return s, nil
}

// GenerateMessage returns our 32-byte SPAKE2 message (precomputed).
func (s *SPAKE2) GenerateMessage() []byte { return s.localMsg }

// ProcessMessage consumes the peer's 32-byte message, computes K and
// derives the 64-byte auth_key. Returns the peer's expected verification
// hash (what the OTHER side must present) via ExpectedVerificationHash.
func (s *SPAKE2) ProcessMessage(remote []byte) error {
	if len(remote) != 32 {
		return errors.New("spake2: message must be 32 bytes")
	}
	p, err := new(edwards25519.Point).SetBytes(remote)
	if err != nil {
		return fmt.Errorf("spake2: bad point: %w", err)
	}
	// Q = their_msg - w*(N if Alice else M);  K = (8x)*Q (Alice) / (8y)*Q (Bob)
	// using the RANDOM per-session scalar, not the password scalar
	// (spake2.js:208-278: K = (8*x)*Q with x the private key).
	wblind := pointN
	if s.isBob {
		wblind = pointM
	}
	q := p.Add(p, new(edwards25519.Point).Negate(new(edwards25519.Point).ScalarMult(s.scalar, wblind)))
	k := new(edwards25519.Point).ScalarMult(s.priv, q)
	k = k.MultByCofactor(k)
	s.remoteMsg = remote

	s.authKey = s.transcript(k.Bytes())
	return nil
}

// transcript: SHA512 over 6 length-prefixed fields (u64 LE prefixes).
func (s *SPAKE2) transcript(kb []byte) []byte {
	h := sha512.New()
	putField := func(b []byte) {
		var lenBuf [8]byte
		binary.LittleEndian.PutUint64(lenBuf[:], uint64(len(b)))
		h.Write(lenBuf[:])
		h.Write(b)
	}
	// Alice first regardless of our role (transcript is role-ordered).
	alice, bob := s.localName, s.remoteName
	tMsg, sMsg := s.localMsg, s.remoteMsg
	if s.isBob {
		// we are Bob: our message is S*, remote is T*
		alice, bob = s.remoteName, s.localName
		tMsg, sMsg = s.remoteMsg, s.localMsg
	}
	putField([]byte(alice))
	putField([]byte(bob))
	putField(tMsg)
	putField(sMsg)
	putField(kb)
	putField(s.pwHash)
	return h.Sum(nil)
}

// VerificationHash computes our outgoing hash:
// HMAC-SHA256(auth_key, role || u32BE|local || u32BE|remote) with our own
// names (spake2.js:283-308, 314-317).
func (s *SPAKE2) VerificationHash(role string) ([]byte, error) {
	if s.authKey == nil {
		return nil, errors.New("spake2: not processed yet")
	}
	return verificationHash(s.authKey, role, s.localName, s.remoteName), nil
}

func verificationHash(authKey []byte, role, local, remote string) []byte {
	msg := []byte(role)
	var lb [4]byte
	binary.BigEndian.PutUint32(lb[:], uint32(len(local)))
	msg = append(msg, lb[:]...)
	msg = append(msg, []byte(local)...)
	var rb [4]byte
	binary.BigEndian.PutUint32(rb[:], uint32(len(remote)))
	msg = append(msg, rb[:]...)
	msg = append(msg, []byte(remote)...)

	mac := hmac.New(sha256.New, authKey)
	mac.Write(msg)
	return mac.Sum(nil)
}

// VerifyPeerHash constant-time compares the peer's verification hash.
// The peer computed its hash with ITS local/remote names — from our
// perspective that is remote/local swapped (spake2.js:323-326:
// getExpectedVerificationHash swaps the ids).
func (s *SPAKE2) VerifyPeerHash(peerRole string, got []byte) error {
	if s.authKey == nil {
		return errors.New("spake2: not processed yet")
	}
	want := verificationHash(s.authKey, peerRole, s.remoteName, s.localName)
	if !hmac.Equal(want, got) {
		return errors.New("spake2: verification hash mismatch")
	}
	return nil
}

func (s *SPAKE2) AuthKey() []byte { return s.authKey }
