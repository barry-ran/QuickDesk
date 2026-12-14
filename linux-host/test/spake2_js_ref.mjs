// JS-side SPAKE2 interop driver using the WebClient's own implementation
// (js/auth/spake2.js Spake2Authenticator, client/Alice role).
//
// Usage: node spake2_js_ref.mjs <device_id> <access_code> <client_jid> <host_jid>
// stdin:  line1 = host spake-message (base64 S*), line2 = host verification-hash (base64)
// stdout: line1 = client spake-message (base64 T*)
//         line2 = client verification-hash (base64)
//         line3 = auth key (hex) or "REJECTED <reason>"
import { Spake2Authenticator } from '../../WebClient/js/auth/spake2.js';
import crypto from 'crypto';

const [, , deviceId, accessCode, clientJid, hostJid] = process.argv;

// sharedSecretHash per auth-util.js:20-23 / session.js:83-84
const sharedSecret = crypto.createHmac('sha256', Buffer.from(deviceId, 'utf8'))
  .update(Buffer.from(deviceId + accessCode, 'utf8')).digest();

const auth = new Spake2Authenticator(clientJid, hostJid, new Uint8Array(sharedSecret));
await auth.initialize();
auth.getFirstNegotiationMessage(); // supported-methods only (matches session-initiate)

const chunks = [];
process.stdin.on('data', (d) => chunks.push(d));
process.stdin.on('end', async () => {
  const lines = Buffer.concat(chunks).toString().trim().split('\n');
  const hostSpake = lines[0], hostVhash = lines[1];
  await auth.processMessage({
    method: 'spake2_curve25519',
    certificate: '',
    spakeMessage: hostSpake,
    verificationHash: hostVhash,
  });
  const state = auth.getState();
  if (state === 'REJECTED' || state === 'rejected') {
    process.stdout.write('REJECTED ' + (auth.rejectionReason || '') + '\n');
    return;
  }
  const msg = auth.getNextMessage();
  process.stdout.write(msg.spakeMessage + '\n');
  process.stdout.write(msg.verificationHash + '\n');
  const key = auth.getAuthKey();
  process.stdout.write(Buffer.from(key).toString('hex') + '\n');
});
