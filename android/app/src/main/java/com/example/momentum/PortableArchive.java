package com.example.momentum;

import java.io.*;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.*;
import java.util.regex.Pattern;
import javax.crypto.BadPaddingException;
import javax.crypto.Cipher;
import javax.crypto.IllegalBlockSizeException;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/** Flat, streaming backup of a frozen snapshot. The caller owns all provider streams. */
public final class PortableArchive {
    private static final int MAGIC = 0x4d544201; // MTB, format 1
    private static final int CHUNK = 256 * 1024;
    private static final int TAG = 16;
    private static final long MAX_TOTAL = 8L << 30;
    private static final int MAX_FILES = 100_002;
    private static final String MANIFEST = "manifest.json";
    private static final String RECORDS = "records.hive";
    private static final Pattern HASH = Pattern.compile("[0-9a-f]{64}");
    private static final SecureRandom RANDOM = new SecureRandom();

    private PortableArchive() {}

    /** Public error category only. No document, record or key details. */
    public static final class InvalidBackupException extends IOException {
        private static final long serialVersionUID = 1L;
        private InvalidBackupException() { super("Invalid or incomplete Momentum backup"); }
    }

    private static void require(boolean ok) throws InvalidBackupException {
        if (!ok) throw new InvalidBackupException();
    }

    private static String hex(byte[] bytes) {
        String digits = "0123456789abcdef";
        StringBuilder text = new StringBuilder(bytes.length * 2);
        for (byte b : bytes) text.append(digits.charAt((b & 255) >> 4)).append(digits.charAt(b & 15));
        return text.toString();
    }

    public static String newKey() {
        byte[] bytes = new byte[32];
        RANDOM.nextBytes(bytes);
        try { return hex(bytes); }
        finally { Arrays.fill(bytes, (byte) 0); }
    }

    // Each key is random, not a human password. A fresh 96-bit nonce base is drawn
    // for every copy. Binding the base and the frame index also prevents splicing.
    private static final class Frames {
        final byte[] base = new byte[12];
        final SecretKeySpec key;
        int index;

        Frames(String code) throws IOException {
            require(code != null && code.matches("[0-9a-fA-F]{64}"));
            byte[] decoded = new byte[32];
            for (int i = 0; i < decoded.length; i++)
                decoded[i] = (byte) Integer.parseInt(code.substring(i * 2, i * 2 + 2), 16);
            key = new SecretKeySpec(decoded, "AES");
            Arrays.fill(decoded, (byte) 0);
        }

        Cipher next(int mode) throws GeneralSecurityException {
            byte[] nonce = base.clone();
            for (int i = 0; i < 4; i++) nonce[11 - i] ^= (byte) (index >>> (8 * i));
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(mode, key, new GCMParameterSpec(TAG * 8, nonce));
            cipher.updateAAD(ByteBuffer.allocate(20).putInt(MAGIC).put(base).putInt(index++).array());
            return cipher;
        }

        void write(DataOutputStream out, byte[] data, int length) throws IOException, GeneralSecurityException {
            out.writeInt(length);
            out.write(next(Cipher.ENCRYPT_MODE).doFinal(data, 0, length));
        }

        byte[] read(DataInputStream in, int min, int max) throws IOException, GeneralSecurityException {
            int length = in.readInt();
            require(length >= min && length <= max);
            byte[] encrypted = new byte[length + TAG];
            in.readFully(encrypted);
            return next(Cipher.DECRYPT_MODE).doFinal(encrypted);
        }
    }

    private static boolean allowed(String name) {
        return MANIFEST.equals(name) || RECORDS.equals(name) || HASH.matcher(name).matches();
    }

    private static File[] snapshot(File directory) throws IOException {
        File[] files = directory.listFiles();
        if (files == null || !new File(directory, MANIFEST).isFile() || !new File(directory, RECORDS).isFile())
            throw new IOException("Snapshot unavailable");
        require(files.length >= 2 && files.length <= MAX_FILES);
        for (File file : files) {
            require(allowed(file.getName()));
            if (!file.isFile() || !file.equals(file.getCanonicalFile())) throw new IOException("Snapshot unavailable");
        }
        Arrays.sort(files);
        return files;
    }

    public static void save(File directory, String code, OutputStream output)
            throws IOException, GeneralSecurityException {
        File[] files = snapshot(directory.getCanonicalFile());
        long total = 0;
        for (File file : files) {
            require(file.length() <= MAX_TOTAL - total);
            total += file.length();
        }
        Frames frames = new Frames(code);
        RANDOM.nextBytes(frames.base);
        DataOutputStream out = new DataOutputStream(output);
        out.writeInt(MAGIC);
        out.write(frames.base);
        frames.write(out, ByteBuffer.allocate(12).putInt(files.length).putLong(total).array(), 12);
        byte[] block = new byte[CHUNK];
        for (File file : files) {
            long remaining = file.length();
            require(remaining <= total);
            total -= remaining;
            byte[] name = file.getName().getBytes(StandardCharsets.UTF_8);
            byte[] metadata = ByteBuffer.allocate(8 + name.length).putLong(remaining).put(name).array();
            frames.write(out, metadata, metadata.length);
            try (DataInputStream in = new DataInputStream(new FileInputStream(file))) {
                while (remaining > 0) {
                    int n = (int) Math.min(remaining, CHUNK);
                    in.readFully(block, 0, n);
                    frames.write(out, block, n);
                    remaining -= n;
                }
                require(in.read() == -1);
            }
        }
        require(total == 0);
        out.flush();
    }

    /** Reopen the selected provider document and compare every decrypted byte to the snapshot. */
    public static void verify(File directory, String code, InputStream input)
            throws IOException, GeneralSecurityException {
        read(directory.getCanonicalFile(), code, input, false);
    }

    /** Only an empty, caller-created private staging directory can be a restore target. */
    public static void restore(File directory, String code, InputStream input)
            throws IOException, GeneralSecurityException {
        read(directory.getCanonicalFile(), code, input, true);
    }

    private static void read(File dir, String code, InputStream input, boolean restore)
            throws IOException, GeneralSecurityException {
        try {
            decode(dir, code, input, restore);
        } catch (EOFException | BadPaddingException | IllegalBlockSizeException malformed) {
            // Includes AEADBadTagException. Leave provider errors and storage failures distinct.
            throw new InvalidBackupException();
        }
    }

    private static void decode(File dir, String code, InputStream input, boolean restore)
            throws IOException, GeneralSecurityException {
        Frames frames = new Frames(code);
        DataInputStream in = new DataInputStream(input);
        require(in.readInt() == MAGIC);
        in.readFully(frames.base);
        ByteBuffer header = ByteBuffer.wrap(frames.read(in, 12, 12));
        int count = header.getInt();
        long total = header.getLong();
        require(count >= 2 && count <= MAX_FILES && total >= 0 && total <= MAX_TOTAL);
        if (restore) {
            String[] existing = dir.list();
            if (existing == null || existing.length != 0 || total > dir.getUsableSpace())
                throw new IOException("Staging storage unavailable");
        } else {
            require(snapshot(dir).length == count);
        }
        Set<String> names = new HashSet<>();
        List<File> created = new ArrayList<>();
        boolean finished = false;
        try {
            byte[] original = restore ? null : new byte[CHUNK];
            for (int i = 0; i < count; i++) {
                byte[] metadata = frames.read(in, 9, 72);
                long remaining = ByteBuffer.wrap(metadata).getLong();
                String name = new String(metadata, 8, metadata.length - 8, StandardCharsets.UTF_8);
                require(allowed(name) && names.add(name) && remaining >= 0 && remaining <= total);
                total -= remaining;
                File file = new File(dir, name);
                if (restore) {
                    if (!file.createNewFile()) throw new IOException("Staging storage unavailable");
                    created.add(file);
                }
                MessageDigest hash = MessageDigest.getInstance("SHA-256");
                try (FileOutputStream out = restore ? new FileOutputStream(file) : null;
                     DataInputStream src = restore ? null : new DataInputStream(new FileInputStream(file))) {
                    while (remaining > 0) {
                        int n = (int) Math.min(remaining, CHUNK);
                        byte[] block = frames.read(in, n, n);
                        hash.update(block);
                        if (restore) out.write(block);
                        else {
                            try { src.readFully(original, 0, n); }
                            catch (EOFException changed) { throw new IOException("Snapshot changed"); }
                            for (int j = 0; j < n; j++) require(original[j] == block[j]);
                        }
                        remaining -= n;
                    }
                    if (!restore) require(src.read() == -1);
                }
                if (HASH.matcher(name).matches()) require(name.equals(hex(hash.digest())));
            }
            require(total == 0 && names.contains(MANIFEST) && names.contains(RECORDS) && in.read() == -1);
            finished = true;
        } finally {
            // Never touch a pre-existing file or anything outside private staging.
            if (!finished) for (File file : created) file.delete();
        }
    }
}
