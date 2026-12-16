import com.quickcoder.quickdesk_android.LanKeyExchange;
import java.security.GeneralSecurityException;
import java.util.Arrays;

public final class LanKeyExchangeTest {
    public static void main(String[] args) throws Exception {
        String a = "a".repeat(32);
        String b = "b".repeat(32);
        byte[] first = LanKeyExchange.open(a);
        byte[] second = LanKeyExchange.open(b);
        byte[] x = LanKeyExchange.agree(a,second);
        byte[] y = LanKeyExchange.agree(b,first);
        if (x.length!=32 || !Arrays.equals(x,y) || Arrays.equals(first,second)) {
            throw new AssertionError("ECDH mismatch");
        }
        try {
            LanKeyExchange.agree(a,second);
            throw new AssertionError("Reused key accepted");
        } catch (GeneralSecurityException expected) { }
        LanKeyExchange.open(a);
        byte[] invalid = new byte[65];
        invalid[0] = 4;
        try {
            LanKeyExchange.agree(a,invalid);
            throw new AssertionError("Invalid point accepted");
        } catch (GeneralSecurityException expected) { }
        System.out.println("P-256 agreement, one-shot and point validation passed");
    }
}
