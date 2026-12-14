// JS-side SPAKE2 interop test using the WebClient's own implementation.
// Alice (client) via WebClient spake2.js-compatible inline code; outputs
// are written to stdout for the Go test to consume.
// Uses the same crypto primitives as the browser build (@noble/curves).
const { ec, edwards } = (() => {
  try { return require('@noble/curves/ed25519'); } catch { return {}; }
})();

// Minimal reimplementation following js/auth/spake2.js exactly.
const sha512 = require('crypto').createHash;

const M_HEX = '5ada7e4bf6ddd9adb6626d32131c6b5c51a1e347a3478f53cfcf441b88eed12e';
const N_HEX = '10e3df0ae37d8e7a99b5fe74b44672103dbddcbd06af680d71329a11693bc778';

// Use noble-ed25519 via @noble/curves if present; otherwise fail loudly.
let curve;
try {
  curve = require('@noble/curves').ed25519;
} catch (e) {
  try { curve = require('@noble/ed25519'); } catch (e2) {}
}
if (!curve || !curve.ProjectivePoint) {
  console.error('NEED_NOBLE');
  process.exit(2);
}

const G = curve.ProjectivePoint.BASE;
function hexToBytes(h) { return Uint8Array.from(h.match(/.{2}/g).map(x => parseInt(x, 16))); }
function bytesToHex(b) { return Buffer.from(b).toString('hex'); }

function scReduce(bytes64) {
  // ed25519 scalar from uniform 64 bytes, mod l
  return curve.utils.normBytesToScalar
    ? curve.utils.normBytesToScalar(bytes64)
    : undefined;
}

console.error('PRIMITIVES_OK');
