import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.GeneralSecurityException;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.cert.X509Certificate;
import java.util.HexFormat;
import javax.naming.NamingException;
import javax.naming.ldap.LdapName;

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

            if (!(keystore.getCertificate(alias) instanceof X509Certificate certificate)) {
                System.exit(1);
                return;
            }
            var subject = new LdapName(certificate.getSubjectX500Principal().getName());
            for (var rdn : subject.getRdns()) {
                var cn = rdn.toAttributes().get("CN");
                if (cn != null && "Android Debug".equalsIgnoreCase(cn.get().toString().trim())) {
                    System.exit(3);
                }
            }
            byte[] digest = MessageDigest.getInstance("SHA-256").digest(certificate.getEncoded());
            String fingerprint = HexFormat.of().formatHex(digest);
            if (!fingerprint.equalsIgnoreCase(System.getenv("MOMENTUM_RELEASE_CERT_SHA256"))) {
                System.exit(2);
            }
        } catch (GeneralSecurityException | IOException | NamingException error) {
            System.exit(1);
        }
    }
}
