import java.io.OutputStream;
import java.nio.file.Path;
import java.security.DigestInputStream;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.cert.X509Certificate;
import java.util.HashMap;
import java.util.HashSet;
import java.util.HexFormat;
import java.util.Locale;
import java.util.Map;
import java.util.jar.JarFile;
import javax.naming.ldap.LdapName;

/** Validate the approved upload key and every bundle member, even META-INF payloads. */
final class VerifyPlayJar {
    private static void require(boolean valid) {
        if (!valid) throw new SecurityException("Invalid Play bundle or certificate");
    }

    private static void checkCertificate(X509Certificate cert) throws Exception {
        cert.checkValidity();
        var hash = MessageDigest.getInstance("SHA-256").digest(cert.getEncoded());
        require(HexFormat.of().formatHex(hash).equalsIgnoreCase(System.getenv("PLAY_UPLOAD_SHA256")));
        for (var rdn : new LdapName(cert.getSubjectX500Principal().getName()).getRdns()) {
            var cn = rdn.toAttributes().get("CN");
            if (cn != null) require(!"Android Debug".equalsIgnoreCase(cn.get().toString().trim()));
        }
    }

    private static Map<String, String> entries(String path, boolean signed) throws Exception {
        var digests = new HashMap<String, String>();
        var names = new HashSet<String>();
        int signatureFiles = 0;
        int blocks = 0;
        try (var jar = new JarFile(path, true)) {
            var files = jar.entries();
            var digest = MessageDigest.getInstance("SHA-256");
            while (files.hasMoreElements()) {
                var entry = files.nextElement();
                var name = entry.getName();
                require(names.add(name));
                require(!name.startsWith("/") && !name.contains("\\") && !("/" + name + "/").contains("/../"));
                if (entry.isDirectory()) {
                    require(entry.getSize() == 0);
                    continue;
                }
                var upper = name.toUpperCase(Locale.ROOT);
                if (upper.equals("META-INF/MANIFEST.MF")) {
                    require(name.equals(upper));
                    continue;
                }
                if (upper.matches("META-INF/([^/]+\\.(SF|RSA|DSA|EC)|SIG-[^/]+)")) {
                    require(signed);
                    if (name.equals("META-INF/UPLOAD.SF")) signatureFiles++;
                    else {
                        require(name.matches("META-INF/UPLOAD\\.(RSA|DSA|EC)"));
                        blocks++;
                    }
                    continue;
                }
                // JarFile authenticates each payload only after it has been read to EOF.
                try (var stream = new DigestInputStream(jar.getInputStream(entry), digest)) {
                    stream.transferTo(OutputStream.nullOutputStream());
                }
                digests.put(name, HexFormat.of().formatHex(digest.digest()));
                if (signed) {
                    var signers = entry.getCodeSigners();
                    require(signers != null && signers.length == 1);
                    var leaf = signers[0].getSignerCertPath().getCertificates().get(0);
                    checkCertificate((X509Certificate) leaf);
                }
            }
        }
        require(digests.containsKey("BundleConfig.pb") && digests.containsKey("base/manifest/AndroidManifest.xml"));
        if (signed) require(signatureFiles == 1 && blocks == 1);
        return digests;
    }

    public static void main(String[] args) throws Exception {
        require(args.length == 1 || args.length == 2);
        var original = entries(args[0], false);
        if (args.length == 2) {
            require(original.equals(entries(args[1], true)));
        } else {
            var file = Path.of(System.getenv("PLAY_UPLOAD_KEYSTORE_PATH")).toFile();
            var store = KeyStore.getInstance(file, System.getenv("PLAY_UPLOAD_KEYSTORE_PASSWORD").toCharArray());
            var alias = System.getenv("PLAY_UPLOAD_KEY_ALIAS");
            require(store.getKey(alias, System.getenv("PLAY_UPLOAD_KEY_PASSWORD").toCharArray()) instanceof PrivateKey);
            checkCertificate((X509Certificate) store.getCertificate(alias));
        }
    }
}
