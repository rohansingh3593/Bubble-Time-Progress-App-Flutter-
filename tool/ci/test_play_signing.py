"""Synthetic AAB signing fixtures. Never inherit production credentials."""

from hashlib import sha256
import os
from pathlib import Path
import secrets
import shutil
import subprocess
from tempfile import TemporaryDirectory
import unittest
import zipfile


ROOT = Path(__file__).resolve().parent
SCRIPT = ROOT / "sign_play_bundle.sh"
VERIFIER = ROOT / "VerifyPlayJar.java"


class PlayBundleSigningTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not all(shutil.which(tool) for tool in ("bash", "java", "keytool")):
            raise unittest.SkipTest("Requires Bash and JDK 17 or newer")
        directory = TemporaryDirectory(prefix="play disposable ")
        cls.addClassCleanup(directory.cleanup)
        cls.work = Path(directory.name)
        cls.source = cls.work / "unsigned.aab"
        with zipfile.ZipFile(cls.source, "w") as bundle:
            bundle.writestr("BundleConfig.pb", b"synthetic")
            bundle.writestr("base/manifest/AndroidManifest.xml", b"fixture")
            bundle.writestr("base/dex/classes.dex", b"abc")
            bundle.writestr("META-INF/com.example/metadata", b"metadata")
        cls.digest = sha256(cls.source.read_bytes()).hexdigest()
        cls.password = secrets.token_hex(20)
        cls.env = {k: os.environ[k] for k in ("PATH", "JAVA_HOME", "TMPDIR", "SYSTEMROOT") if k in os.environ}
        cls.env.update(PLAY_UPLOAD_KEYSTORE_PATH=str(cls.work / "test.p12"),
                       PLAY_UPLOAD_KEYSTORE_PASSWORD=cls.password,
                       PLAY_UPLOAD_KEY_PASSWORD=cls.password,
                       PLAY_UPLOAD_KEY_ALIAS="test-upload",
                       PLAY_APP_SIGNING_SHA256=sha256(b"separate synthetic app signer").hexdigest())
        options = ["-keystore", cls.env["PLAY_UPLOAD_KEYSTORE_PATH"], "-storetype", "PKCS12",
                   "-alias", cls.env["PLAY_UPLOAD_KEY_ALIAS"], "-storepass:env", "PLAY_UPLOAD_KEYSTORE_PASSWORD"]
        subprocess.run(["keytool", "-genkeypair", *options, "-keyalg", "RSA", "-dname", "CN=Disposable",
                        "-keypass:env", "PLAY_UPLOAD_KEY_PASSWORD"], env=cls.env, check=True, capture_output=True)
        cert = subprocess.check_output(["keytool", "-exportcert", *options],
                                       env=cls.env, stderr=subprocess.DEVNULL)
        cls.env["PLAY_UPLOAD_SHA256"] = sha256(cert).hexdigest().upper()
        cls.signed = cls.work / "signed.aab"
        subprocess.run(["bash", SCRIPT, cls.source, cls.signed, cls.digest], check=True, env=cls.env)

    def reject(self, source=None, digest=None, **overrides):
        source = source or self.source
        destination = self.work / "must not exist.aab"
        result = subprocess.run(["bash", SCRIPT, source, destination, digest or sha256(source.read_bytes()).hexdigest()],
                                env=dict(self.env, **overrides), text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(self.password, result.stderr + result.stdout)
        self.assertFalse(destination.exists())
        self.assertFalse(list(self.work.glob(".play-sign.*")))

    def test_sign_and_refuse_resigning_or_overwriting(self):
        with zipfile.ZipFile(self.signed) as bundle:
            self.assertEqual(bundle.read("base/dex/classes.dex"), b"abc")
            self.assertIn("META-INF/UPLOAD.RSA", bundle.namelist())
        self.assertEqual(sha256(self.source.read_bytes()).hexdigest(), self.digest)
        self.reject(self.signed)
        before = self.signed.read_bytes()
        result = subprocess.run(["bash", SCRIPT, self.source, self.signed, self.digest],
                                env=self.env, capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(before, self.signed.read_bytes())

    def test_reject_unapproved_input_or_key(self):
        self.reject(digest="0" * 64)
        self.reject(PLAY_UPLOAD_SHA256="1" * 64)
        self.reject(PLAY_APP_SIGNING_SHA256=self.env["PLAY_UPLOAD_SHA256"].lower())
        self.reject(PLAY_UPLOAD_KEY_PASSWORD="wrong")
        self.reject(PLAY_UPLOAD_KEYSTORE_PASSWORD="")

    def test_reject_modified_unsigned_and_removed_payloads(self):
        for change in ("modify", "append", "remove"):
            with self.subTest(change=change):
                target = self.work / f"{change}.aab"
                with zipfile.ZipFile(self.signed) as original, zipfile.ZipFile(target, "w") as altered:
                    for name in original.namelist():
                        content = original.read(name)
                        if name == "base/dex/classes.dex":
                            if change == "remove":
                                continue
                            if change == "modify":
                                content = b"xyz"
                        altered.writestr(name, content)
                    if change == "append":
                        altered.writestr("META-INF/extra", b"unsigned")
                result = subprocess.run(["java", VERIFIER, self.source, target],
                                        env=self.env, capture_output=True)
                self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
