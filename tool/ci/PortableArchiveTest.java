import com.example.momentum.PortableArchive;

import java.io.*;
import java.nio.file.*;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.*;

/** Host-side format tests using only synthetic files and disposable recovery codes. */
public final class PortableArchiveTest {
    interface Operation { void run() throws Exception; }

    static void check(boolean valid) {
        if (!valid) throw new AssertionError("Backup invariant violated");
    }

    static void rejects(Operation operation) throws Exception {
        try { operation.run(); }
        catch (GeneralSecurityException | IOException expected) { return; }
        throw new AssertionError("Invalid archive accepted");
    }

    static byte[] write(File dir, String key) throws Exception {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        PortableArchive.save(dir, key, out);
        return out.toByteArray();
    }

    static void rejectsRestore(File target, String key, byte[] bad) throws Exception {
        try {
            PortableArchive.restore(target, key, new ByteArrayInputStream(bad));
            throw new AssertionError("Invalid archive accepted");
        } catch (PortableArchive.InvalidBackupException expected) {
            check(Objects.requireNonNull(target.list()).length == 0);
        }
    }

    static void verifyStorageFailures(File target, String key, byte[] valid) throws Exception {
        File full = new File(target.getPath()) {
            @Override public File getCanonicalFile() { return this; }
            @Override public long getUsableSpace() { return 0; }
        };
        try {
            PortableArchive.restore(full, key, new ByteArrayInputStream(valid));
            throw new AssertionError("Low storage ignored");
        } catch (IOException storage) {
            check(!(storage instanceof PortableArchive.InvalidBackupException));
            check(Objects.requireNonNull(target.list()).length == 0);
        }

        // Fail after the first authenticated chunk has reached disk.
        InputStream interrupted = new FilterInputStream(new ByteArrayInputStream(valid)) {
            @Override public int read(byte[] buffer, int off, int length) throws IOException {
                for (File stagingFile : Objects.requireNonNull(target.listFiles())) {
                    if (stagingFile.length() > 0) throw new InterruptedIOException();
                }
                return super.read(buffer, off, length);
            }
        };
        try {
            PortableArchive.restore(target, key, interrupted);
            throw new AssertionError("Interrupted document accepted");
        } catch (InterruptedIOException expected) {
            check(Objects.requireNonNull(target.list()).length == 0);
        }
    }

    public static void main(String[] args) throws Exception {
        Path temp = Files.createTempDirectory("synthetic-backup");
        try {
            Path src = Files.createDirectory(temp.resolve("source"));
            File snapshot = src.toFile();
            File empty = Files.createDirectory(temp.resolve("empty")).toFile();
            Files.writeString(src.resolve("manifest.json"), "{\"schema\":1}");
            Files.write(src.resolve("records.hive"), new byte[0]);
            byte[] image = new byte[2 * 256 * 1024 + 17];
            new Random(42).nextBytes(image);
            String name = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(image));
            Files.write(src.resolve(name), image);
            String key = PortableArchive.newKey();
            check(key.matches("[a-f0-9]{64}"));
            byte[] first = write(snapshot, key);
            byte[] second = write(snapshot, key);
            check(!Arrays.equals(first, second));
            for (byte[] archive : new byte[][]{first, second}) {
                PortableArchive.verify(snapshot, key, new ByteArrayInputStream(archive));
            }
            verifyStorageFailures(empty, key, first);
            rejectsRestore(empty, PortableArchive.newKey(), first);
            rejectsRestore(empty, "incomplete", first);
            rejectsRestore(empty, key, Arrays.copyOf(first, first.length + 1));
            for (int pos : new int[]{0, 3, 7, 16, 100, first.length / 2, first.length - 1}) {
                rejectsRestore(empty, key, Arrays.copyOf(first, pos));
                byte[] damaged = first.clone();
                damaged[pos] ^= 1;
                rejectsRestore(empty, key, damaged);
            }
            byte[] splice = first.clone();
            System.arraycopy(second, 128, splice, 128, second.length - 128);
            rejectsRestore(empty, key, splice);
            PortableArchive.restore(empty, key.toUpperCase(Locale.ROOT), new ByteArrayInputStream(first));
            rejects(() -> PortableArchive.restore(empty, key, new ByteArrayInputStream(first)));
            for (File f : Objects.requireNonNull(snapshot.listFiles()))
                check(Files.mismatch(f.toPath(), empty.toPath().resolve(f.getName())) == -1);
            Files.writeString(src.resolve("records.hive"), "changed");
            rejects(() -> PortableArchive.verify(snapshot, key, new ByteArrayInputStream(first)));
            Files.writeString(src.resolve(name), "incorrect attachment content");
            Path target = Files.createDirectory(temp.resolve("other"));
            rejectsRestore(target.toFile(), key, write(snapshot, key));
            Files.writeString(src.resolve("extra.txt"), "excluded");
            rejects(() -> write(snapshot, key));
            System.out.println("PASS local backup round-trip, independent copies, authentication, low storage, interrupted restore and cleanup");
        } finally {
            try (var paths = Files.walk(temp)) {
                for (Path path : paths.sorted(Comparator.reverseOrder()).toList()) Files.delete(path);
            }
        }
    }
}
