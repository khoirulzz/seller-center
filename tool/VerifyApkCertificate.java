import com.android.apksig.ApkVerifier;
import java.io.File;
import java.security.MessageDigest;
import java.security.cert.X509Certificate;
import java.util.HashSet;
import java.util.HexFormat;
import java.util.Set;

/** Independent APK verification using the SDK-bundled public apksig API. */
public final class VerifyApkCertificate {
    public static void main(String[] args) throws Exception {
        if (args.length != 1) {
            throw new IllegalArgumentException("Expected exactly one APK path");
        }
        ApkVerifier.Result result = new ApkVerifier.Builder(new File(args[0])).build().verify();
        if (!result.isVerified()) {
            throw new SecurityException("APK signature did not verify");
        }

        Set<String> sha256 = new HashSet<>();
        for (X509Certificate certificate : result.getSignerCertificates()) {
            if (certificate == null) {
                throw new SecurityException("APK signer certificate is missing");
            }
            byte[] der = certificate.getEncoded();
            sha256.add(HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(der)));
        }
        if (sha256.size() != 1) {
            throw new SecurityException("Expected one distinct verified APK signer certificate");
        }
        System.out.println("APK_SIGNER_SHA256=" + sha256.iterator().next());
    }
}
