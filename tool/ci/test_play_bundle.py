"""Exercise the Play checks using small synthetic ELF files and archives."""

import hashlib
import json
import struct
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
from zipfile import ZipFile

import verify_play_bundle as play
from verify_apk import PLAY_FIXTURE


def elf(abi, alignment=16384, machine=None, segment=1, address=0):
    kind, expected = play.ABIS[abi]
    is32 = kind == 1
    header = struct.Struct("<16sHHIIIIIHHHHHH" if is32 else "<16sHHIQQQIHHHHHH")
    ph = struct.Struct("<IIIIIIII" if is32 else "<IIQQQQQQ")
    ident = b"\x7fELF" + bytes((kind, 1, 1))
    data = header.pack(ident, 3, machine or expected, 1, 0, header.size, 0, 0,
                       header.size, ph.size, 2, 0, 0, 0)
    for align in (16384, alignment):
        data += (ph.pack(segment, 0, address, 0, 32, 32, 5, align) if is32 else
                 ph.pack(segment, 5, 0, address, 0, 32, 32, align))
    return data


def write_archive(path, contents):
    with ZipFile(path, "w") as archive:
        for name, data in contents.items():
            archive.writestr(name, data)


class PlayBundleTests(unittest.TestCase):
    def setUp(self):
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.aab = self.root / "app.aab"
        self.xml = self.root / "manifest.xml"
        self.sha = "a" * 40
        optional = "".join(f'<uses-feature android:name="{name}" android:required="false"/>'
                           for name in sorted(play.OPTIONAL))
        self.manifest = f"""<manifest xmlns:android="http://schemas.android.com/apk/res/android"
            package="{PLAY_FIXTURE}" android:versionName="1.0" android:versionCode="7">
            <uses-sdk android:minSdkVersion="24" android:targetSdkVersion="36"/>
            <uses-permission android:name="android.permission.RECORD_AUDIO"/>
            {optional}
            <application android:usesCleartextTraffic="false">
              <meta-data android:name="com.example.momentum.SOURCE_COMMIT" android:value="{self.sha}"/>
            </application>
        </manifest>"""
        self.xml.write_text(self.manifest)
        voice = self.root / "voice.json"
        voice.write_text(json.dumps({"files": {"tokens.txt": {
            "bytes": 3, "sha256": hashlib.sha256(b"abc").hexdigest()}}}))
        mock = patch.object(play, "VOICE_MANIFEST", voice)
        mock.start()
        self.addCleanup(mock.stop)
        self.files = {
            "BundleConfig.pb": b"config", "base/manifest/AndroidManifest.xml": b"protobuf",
            play.VOICE + "manifest.json": voice.read_bytes(), play.VOICE + "tokens.txt": b"abc",
            **{f"base/lib/{abi}/{lib}": elf(abi, 4096 if abi == "armeabi-v7a" else 16384)
               for abi in play.ABIS for lib in play.LIBRARIES},
        }
        write_archive(self.aab, self.files)

    def verify(self, disposable=True):
        return play.verify_bundle(self.aab, self.xml, PLAY_FIXTURE, self.sha, "1.0", 7, disposable)

    def test_report_and_fixture_boundary(self):
        result = self.verify()
        self.assertEqual(result["sha256"], hashlib.sha256(self.aab.read_bytes()).hexdigest())
        self.assertEqual(result["abis"], ["arm64-v8a", "armeabi-v7a", "x86_64"])
        self.assertEqual(result["target_sdk"], 36)
        with self.assertRaises(ValueError):
            self.verify(False)

    def test_only_exact_tracked_notices_may_accompany_the_model(self):
        (self.root / "WHISPER_LICENSE.txt").write_bytes(b"notice")
        files = {**self.files, play.VOICE + "WHISPER_LICENSE.txt": b"notice"}
        write_archive(self.aab, files)
        self.verify()
        for name in ("WHISPER_LICENSE.txt", "untracked.txt"):
            write_archive(self.aab, {**files, play.VOICE + name: b"wrong"})
            with self.assertRaises(ValueError):
                self.verify()

    def test_rejects_unexpected_manifest(self):
        for original, changed in [
            (PLAY_FIXTURE, "org.other.app"), (self.sha, "b" * 40), ('"7"', '"8"'), ('"1.0"', '"1.1"'),
            ('"24"', '"25"'), ('"36"', '"35"'), ('required="false"', 'required="true"'),
            ("android.hardware.camera.any", "android.hardware.fake"),
            ("<application ", '<application android:debuggable="true" '),
            ('usesCleartextTraffic="false"', 'usesCleartextTraffic="true"'),
            ("<application ", '<uses-permission-sdk-23 android:name="android.permission.INTERNET"/><application '),
            ("<application ", '<uses-permission android:name="android.permission.CAMERA"/><application '),
            ("<manifest ", '<!DOCTYPE manifest><manifest '),
        ]:
            with self.subTest(change=changed), self.assertRaises(ValueError):
                self.xml.write_text(self.manifest.replace(original, changed))
                self.verify()

    def test_rejects_private_paths_and_damaged_assets(self):
        for path in ["a.hive", "a.hive.before-5", "a.mtb", "key.jks", "attachments/abc",
                     "key.properties", ".env", "../other", "app_flutter/a", "model.gguf"]:
            with self.subTest(path=path), self.assertRaises(ValueError):
                write_archive(self.aab, {**self.files, "base/assets/" + path: b"private"})
                self.verify()
        for path in ("tokens.txt", "manifest.json", "extra.dat"):
            with self.subTest(path=path), self.assertRaises(ValueError):
                write_archive(self.aab, {**self.files, play.VOICE + path: b"bad"})
                self.verify()

    def test_every_library_and_load_segment_checked(self):
        for abi in play.ABIS:
            path = f"base/lib/{abi}/libapp.so"
            for value in [None, b"bad", elf(abi, alignment=2048 if abi == "armeabi-v7a" else 4096), elf(abi, machine=1),
                          elf(abi, segment=0), elf(abi, address=1)]:
                with self.subTest(abi=abi), self.assertRaises(ValueError):
                    files = self.files.copy()
                    if value is None:
                        del files[path]
                    else:
                        files[path] = value
                    write_archive(self.aab, files)
                    self.verify()
        with self.assertRaises(ValueError):
            write_archive(self.aab, {**self.files, "base/lib/arm64-v8a/libextra.so": elf("arm64-v8a", 4096)})
            self.verify()

    def test_device_split_set(self):
        base, split = self.root / "base.apk", self.root / "arm64.apk"
        write_archive(base, {"AndroidManifest.xml": b"fixture"})
        write_archive(split, {f"lib/arm64-v8a/{name}": elf("arm64-v8a") for name in play.LIBRARIES})
        self.assertEqual(play.verify_split_libraries([base, split], "arm64-v8a"), sorted(play.LIBRARIES))
        for apks, abi in [([base], "arm64-v8a"), ([split], "x86_64"), ([split, split], "arm64-v8a")]:
            with self.subTest(abi=abi), self.assertRaises(ValueError):
                play.verify_split_libraries(apks, abi)


if __name__ == "__main__":
    unittest.main()
