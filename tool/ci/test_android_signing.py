import base64
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
import unittest


SCRIPT = Path(__file__).with_name("verify_android_signing.sh").resolve()
STORE_PASSWORD = "disposable-store-password"
KEY_PASSWORD = "disposable-key-password"
ALIAS = "disposable-signing-alias"


class TestAndroidSigning(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.bash = shutil.which("bash")
        keytool = shutil.which("keytool")
        if not cls.bash or not keytool or not shutil.which("java"):
            raise unittest.SkipTest("Android signing tests require Bash and a JDK")

        cls.tool_env = {
            key: value for key, value in os.environ.items()
            if key.upper() in {"PATH", "SYSTEMROOT", "WINDIR", "JAVA_HOME", "TEMP", "TMP", "TMPDIR"}
        }
        cls.signing_configs = {
            "JKS": cls.generate_fixture(keytool, "JKS", KEY_PASSWORD),
            "PKCS12": cls.generate_fixture(keytool, "PKCS12", STORE_PASSWORD),
            "debug": cls.generate_fixture(keytool, "JKS", KEY_PASSWORD, "CN=Android Debug,O=Android,C=US"),
        }

    @classmethod
    def generate_fixture(cls, keytool, store_type, key_password, subject="CN=Disposable Momentum QA"):
        fixture_env = dict(cls.tool_env, MOMENTUM_KEYSTORE_PASSWORD=STORE_PASSWORD,
                           MOMENTUM_KEY_PASSWORD=key_password)
        with TemporaryDirectory(prefix="android-signing-fixture-") as directory:
            keystore = Path(directory) / "disposable-keystore"
            keystore_args = [
                "-keystore", str(keystore), "-storetype", store_type, "-alias", ALIAS,
                "-storepass:env", "MOMENTUM_KEYSTORE_PASSWORD",
            ]
            subprocess.run(
                [keytool, "-genkeypair", *keystore_args, "-keypass:env", "MOMENTUM_KEY_PASSWORD",
                 "-keyalg", "RSA", "-dname", subject],
                env=fixture_env, capture_output=True, check=True,
            )
            cert = subprocess.check_output(
                [keytool, "-exportcert", *keystore_args], env=fixture_env, stderr=subprocess.DEVNULL,
            )
            return dict(
                MOMENTUM_KEYSTORE_BASE64=base64.b64encode(keystore.read_bytes()).decode(),
                MOMENTUM_KEYSTORE_PASSWORD=STORE_PASSWORD,
                MOMENTUM_KEY_ALIAS=ALIAS,
                MOMENTUM_KEY_PASSWORD=key_password,
                MOMENTUM_KEYSTORE_TYPE=store_type,
                MOMENTUM_RELEASE_CERT_SHA256=hashlib.sha256(cert).hexdigest().upper(),
            )

    def run_verifier(self, store_type="JKS", **overrides):
        config = self.signing_configs[store_type]
        credentials = dict(config, **overrides)
        with TemporaryDirectory(prefix="android-signing-test-") as directory:
            runner_temp = Path(directory)
            result = subprocess.run(
                [self.bash, "-euo", "pipefail", "-c",
                 'source "$1"; prepare_android_signing; '
                 '[[ -s "$MOMENTUM_KEYSTORE_PATH" && ! -v MOMENTUM_KEYSTORE_BASE64 ]]',
                 "signing-test", SCRIPT.as_posix()],
                env=dict(self.tool_env, RUNNER_TEMP=runner_temp.as_posix(), **credentials),
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(list(runner_temp.iterdir()), [])
        output = result.stdout + result.stderr
        for secret in (STORE_PASSWORD, KEY_PASSWORD, ALIAS, config["MOMENTUM_KEYSTORE_BASE64"]):
            self.assertNotIn(secret, output)
        return result

    def test_verified_credentials_remain_available_until_step_exit(self):
        result = self.run_verifier()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_pinned_debug_key_is_still_rejected(self):
        result = self.run_verifier("debug")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("debug certificates are prohibited", result.stderr)

    def test_pkcs12_credentials_verify_and_require_correct_key_password(self):
        result = self.run_verifier("PKCS12")
        self.assertEqual(result.returncode, 0, result.stderr)
        result = self.run_verifier("PKCS12", MOMENTUM_KEY_PASSWORD="incorrect-fixture-value")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("could not open", result.stderr)
        self.assertNotIn("incorrect-fixture-value", result.stderr)

    def test_invalid_signing_configuration_fails_without_leaks(self):
        cases = [
            ("MOMENTUM_KEYSTORE_BASE64", "", "signing configuration is missing"),
            ("MOMENTUM_KEYSTORE_BASE64", "%%%", "Could not decode"),
            ("MOMENTUM_KEYSTORE_PASSWORD", "", "signing configuration is missing"),
            ("MOMENTUM_KEYSTORE_PASSWORD", "incorrect-fixture-value", "could not open"),
            ("MOMENTUM_KEY_ALIAS", "unknown-fixture-alias", "could not open"),
            ("MOMENTUM_KEY_PASSWORD", "incorrect-fixture-value", "could not open"),
            ("MOMENTUM_KEYSTORE_TYPE", "unknown-fixture-type", "Configure a PKCS12 or JKS"),
            ("MOMENTUM_RELEASE_CERT_SHA256", "", "Configure the approved SHA-256"),
            ("MOMENTUM_RELEASE_CERT_SHA256", "malformed", "Configure the approved SHA-256"),
            ("MOMENTUM_RELEASE_CERT_SHA256", "0" * 64, "does not match"),
        ]
        for key, value, message in cases:
            with self.subTest(key=key, value=value):
                result = self.run_verifier(**{key: value})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                if value:
                    self.assertNotIn(value, result.stdout + result.stderr)
