import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.GeneralSecurityException;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.util.HexFormat;

final class VerifyAndroidSigning {
    public static void main(String[] args) {
        try {
            KeyStore keystore = KeyStore.getInstance(System.getenv("MOMENTUM_KEYSTORE_TYPE"));
            Path path = Path.of(System.getenv("MOMENTUM_KEYSTORE_PATH"));
            try (var input = Files.newInputStream(path)) {
                keystore.load(input, System.getenv("MOMENTUM_KEYSTORE_PASSWORD").toCharArray());
            }

            String alias = System.getenv("MOMENTUM_KEY_ALIAS");
            char[] keyPassword = System.getenv("MOMENTUM_KEY_PASSWORD").toCharArray();
            if (!(keystore.getKey(alias, keyPassword) instanceof PrivateKey)) {
                System.exit(1);
            }

            byte[] certificate = keystore.getCertificate(alias).getEncoded();
            byte[] digest = MessageDigest.getInstance("SHA-256").digest(certificate);
            String fingerprint = HexFormat.of().formatHex(digest);
            if (!fingerprint.equalsIgnoreCase(System.getenv("MOMENTUM_RELEASE_CERT_SHA256"))) {
                System.exit(2);
            }
        } catch (GeneralSecurityException | IOException error) {
            System.exit(1);
        }
    }
}
