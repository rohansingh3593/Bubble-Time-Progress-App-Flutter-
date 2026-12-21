import argparse
import base64
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
import unittest

from verify_apk import PRODUCTION_PACKAGE, verify_identity, verify_signer, verify_source_commit, verify_unsigned


SCRIPT = Path(__file__).with_name("verify_android_signing.sh").resolve()
STORE_PASSWORD = "disposable-store-password"
KEY_PASSWORD = "disposable-key-password"
ALIAS = "disposable-signing-alias"


class ProductionSigningWorkflowTests(unittest.TestCase):
    def test_compilation_job_has_no_production_signing_access(self):
        workflow = Path(".github/workflows/production-release.yml").read_text(encoding="utf-8")
        unsigned = workflow.split("\n  unsigned-build:\n", 1)[1].split("\n  protected-signing:\n", 1)[0]
        self.assertIn("build_android_apk.sh", unsigned)
        self.assertIn("record-unsigned", unsigned)
        self.assertNotIn("environment:", unsigned)
        self.assertNotIn("secrets.", unsigned)
        gradle = Path("android/app/build.gradle.kts").read_text(encoding="utf-8")
        self.assertNotIn('signingInputs("MOMENTUM_")', gradle)
        self.assertNotIn('"safeReleaseKey"', gradle)

    def test_signing_job_requires_production_approval_and_verified_artifact(self):
        workflow = Path(".github/workflows/production-release.yml").read_text(encoding="utf-8")
        signing = workflow.split("\n  protected-signing:\n", 1)[1].split("\n  release:\n", 1)[0]
        self.assertIn("environment: production", signing)
        self.assertIn("needs.unsigned-build.result == 'success'", signing)
        self.assertIn("artifact-ids:", signing)
        self.assertLess(signing.index(" check-approval"), signing.index("secrets.ANDROID_RELEASE_KEYSTORE_BASE64"))
        self.assertLess(signing.index(" verify-unsigned"), signing.index("secrets.ANDROID_RELEASE_KEYSTORE_BASE64"))
        self.assertNotIn("flutter build", signing)
        self.assertNotIn("gradlew", signing)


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

    def run_verifier(self, store_type="JKS", *, command=(
            'prepare_android_signing; [[ -s "$MOMENTUM_KEYSTORE_PATH" && ! -v MOMENTUM_KEYSTORE_BASE64 ]]'), **overrides):
        config = self.signing_configs[store_type]
        credentials = dict(config, **overrides)
        with TemporaryDirectory(prefix="android-signing-test-") as directory:
            runner_temp = Path(directory)
            result = subprocess.run(
                [self.bash, "-euo", "pipefail", "-c", 'source "$1"; ' + command,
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

    def test_signer_failure_removes_the_temporary_keystore(self):
        result = self.run_verifier(command='sign_aligned_android_apk false "$RUNNER_TEMP/aligned.apk" '
                                           '"$RUNNER_TEMP/signed.apk"')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Android APK signing failed", result.stderr)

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


def verify_disposable_apk_round_trip(tools, platform):
    """Exercise the CI signing command with the real SDK and a disposable APK and key."""
    TestAndroidSigning.setUpClass()
    bash = TestAndroidSigning.bash
    fixture = TestAndroidSigning.signing_configs["PKCS12"]
    windows = os.name == "nt"
    aapt = tools / ("aapt.exe" if windows else "aapt")
    zipalign = tools / ("zipalign.exe" if windows else "zipalign")
    apksigner = tools / ("apksigner.bat" if windows else "apksigner")
    commit = "a123456789" * 4
    with TemporaryDirectory(prefix="android-signing-round-trip-") as directory:
        workdir = Path(directory)
        runner_temp = workdir / "runner"
        runner_temp.mkdir()
        manifest = workdir / "AndroidManifest.xml"
        manifest.write_text(f'''<manifest xmlns:android="http://schemas.android.com/apk/res/android"
            package="{PRODUCTION_PACKAGE}" android:versionName="0.0.103" android:versionCode="103">
            <uses-sdk android:minSdkVersion="23" android:targetSdkVersion="36" />
            <application android:label="Disposable Signing Fixture">
              <meta-data android:name="com.example.momentum.SOURCE_COMMIT" android:value="{commit}" />
            </application>
            </manifest>''', encoding="utf-8")
        unsigned, aligned, signed = (workdir / name for name in ("unsigned.apk", "aligned.apk", "signed.apk"))
        subprocess.run([aapt, "package", "-f", "-M", manifest, "-I", platform, "-F", unsigned], check=True)
        subprocess.run([zipalign, "-P", "16", "4", unsigned, aligned], check=True)
        env = dict(TestAndroidSigning.tool_env, RUNNER_TEMP=runner_temp.as_posix(),
                   APKSIGNER_JAR=(tools / "lib/apksigner.jar").as_posix(), **fixture)
        subprocess.run([bash, "-euo", "pipefail", "-c", 'source "$1"; '
                        'apksigner() { java -jar "$APKSIGNER_JAR" "$@"; }; sign_aligned_android_apk apksigner "$2" "$3"',
                        "signing-round-trip", SCRIPT.as_posix(), aligned.as_posix(), signed.as_posix()], env=env, check=True)
        if list(runner_temp.iterdir()):
            raise AssertionError("Signing left temporary credentials on disk")
        subprocess.run([zipalign, "-c", "-P", "16", "4", signed], check=True)
        verify_identity(signed, aapt, PRODUCTION_PACKAGE, "0.0.103", 103, False)
        verify_source_commit(signed, aapt, commit)
        verify_signer(signed, apksigner, fixture["MOMENTUM_RELEASE_CERT_SHA256"])
        with unittest.TestCase().assertRaisesRegex(ValueError, "matching the approved SHA-256 fingerprint"):
            verify_signer(signed, apksigner, "0" * 64)
        with unittest.TestCase().assertRaisesRegex(ValueError, "must be unsigned"):
            verify_unsigned(signed, aapt, "0.0.103", 103, commit)
    print("Disposable APK identity, alignment, signature and keystore cleanup verified.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Run the Android signing round trip with a disposable key.")
    parser.add_argument("--build-tools", type=Path, required=True)
    parser.add_argument("--platform-jar", type=Path, required=True)
    args = parser.parse_args()
    verify_disposable_apk_round_trip(args.build_tools.resolve(), args.platform_jar.resolve())
