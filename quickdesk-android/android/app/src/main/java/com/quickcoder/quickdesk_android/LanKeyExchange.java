package com.quickcoder.quickdesk_android;

import java.math.BigInteger;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.interfaces.ECPublicKey;
import java.security.spec.ECFieldFp;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.ECParameterSpec;
import java.security.spec.ECPoint;
import java.security.spec.ECPublicKeySpec;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;
import javax.crypto.KeyAgreement;

/** One-use P-256 keys. No private key is returned to a platform channel. */
public final class LanKeyExchange {
    private static final Map<String, KeyPair> keys = new HashMap<>();

    private LanKeyExchange() {}

    public static synchronized byte[] open(String handle) throws GeneralSecurityException {
        if (handle == null || !handle.matches("[0-9a-f]{32}") || keys.containsKey(handle)
                || keys.size() >= 12) {
            throw new GeneralSecurityException("Invalid key handle");
        }
        KeyPairGenerator generator = KeyPairGenerator.getInstance("EC");
        generator.initialize(new ECGenParameterSpec("secp256r1"));
        KeyPair key = generator.generateKeyPair();
        ECPoint point = ((ECPublicKey) key.getPublic()).getW();
        byte[] raw = new byte[65];
        raw[0] = 4;
        coordinate(point.getAffineX(), raw, 1);
        coordinate(point.getAffineY(), raw, 33);
        keys.put(handle, key);
        return raw;
    }

    private static void coordinate(BigInteger n, byte[] raw, int offset) {
        byte[] b = n.toByteArray();
        int count = Math.min(32, b.length);
        System.arraycopy(b, b.length-count, raw, offset+32-count, count);
    }

    public static synchronized void close(String handle) {
        keys.remove(handle);
    }

    public static synchronized byte[] agree(String handle, byte[] peer) throws GeneralSecurityException {
        KeyPair pair = keys.remove(handle);
        if (pair == null || peer == null || peer.length != 65 || peer[0] != 4) {
            throw new GeneralSecurityException("Invalid key");
        }
        ECParameterSpec params = ((ECPublicKey)pair.getPublic()).getParams();
        BigInteger x = new BigInteger(1, Arrays.copyOfRange(peer, 1, 33));
        BigInteger y = new BigInteger(1, Arrays.copyOfRange(peer, 33, 65));
        BigInteger p = ((ECFieldFp)params.getCurve().getField()).getP();
        BigInteger a = params.getCurve().getA();
        BigInteger b = params.getCurve().getB();
        // Validate uncompressed coordinates even on providers that accept raw points.
        if (x.compareTo(p) >= 0 || y.compareTo(p) >= 0 ||
                !y.multiply(y).mod(p).equals(x.multiply(x).add(a).multiply(x).add(b).mod(p))) {
            throw new GeneralSecurityException("Invalid public key");
        }
        ECPublicKeySpec spec = new ECPublicKeySpec(new ECPoint(x,y),params);
        KeyAgreement agreement = KeyAgreement.getInstance("ECDH");
        agreement.init(pair.getPrivate());
        agreement.doPhase(KeyFactory.getInstance("EC").generatePublic(spec),true);
        byte[] result = agreement.generateSecret();
        if (result.length != 32) throw new GeneralSecurityException("Invalid ECDH output");
        return result;
    }
}
