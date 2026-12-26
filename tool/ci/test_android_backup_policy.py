"""Check that Android backups cover the portable Hive database and attachments."""

from pathlib import Path
import unittest

from defusedxml.ElementTree import parse


ANDROID = "{http://schemas.android.com/apk/res/android}"
APP = Path(__file__).resolve().parents[2] / "android/app/src/main"
PORTABLE_DATA = [
    {"domain": "root", "path": "app_flutter/attachments"},
    {"domain": "root", "path": "app_flutter/tasksbox.hive"},
]


class AndroidBackupPolicyTests(unittest.TestCase):
    def read_rules(self, attribute):
        manifest = parse(APP / "AndroidManifest.xml", forbid_dtd=True)
        application = manifest.getroot().find("application")
        self.assertEqual(application.get(f"{ANDROID}allowBackup"), "true")
        resource = application.get(f"{ANDROID}{attribute}", "")
        self.assertRegex(resource, r"\A@xml/[a-z0-9_]+\Z")
        rules_path = APP / "res/xml" / f"{resource.removeprefix('@xml/')}.xml"
        return parse(rules_path, forbid_dtd=True).getroot()

    def assert_portable_data(self, section):
        self.assertEqual([rule.tag for rule in section], ["include", "include"])
        self.assertEqual(sorted((rule.attrib for rule in section), key=lambda rule: rule["path"]),
                         PORTABLE_DATA)

    def test_legacy_android_restores_only_portable_data(self):
        rules = self.read_rules("fullBackupContent")
        self.assertEqual(rules.tag, "full-backup-content")
        self.assert_portable_data(rules)

    def test_android_cloud_backup_requires_encryption_capability(self):
        rules = self.read_rules("dataExtractionRules")
        self.assertEqual(rules.tag, "data-extraction-rules")
        cloud = rules.find("cloud-backup")
        self.assertEqual(cloud.get("disableIfNoEncryptionCapabilities"), "true")
        self.assert_portable_data(cloud)

    def test_android_device_transfer_restores_the_same_portable_data(self):
        rules = self.read_rules("dataExtractionRules")
        self.assertEqual([section.tag for section in rules], ["cloud-backup", "device-transfer"])
        self.assert_portable_data(rules.find("device-transfer"))

    def test_play_release_explicitly_removes_network_access(self):
        overlay = parse(APP.parent / "playRelease/AndroidManifest.xml", forbid_dtd=True).getroot()
        self.assertEqual(overlay.find("application").get(f"{ANDROID}usesCleartextTraffic"), "false")
        removed = {node.get(f"{ANDROID}name") for node in overlay.findall("uses-permission")
                   if node.get("{http://schemas.android.com/tools}node") == "remove"}
        self.assertTrue({"android.permission.INTERNET", "android.permission.ACCESS_NETWORK_STATE"} <= removed)
