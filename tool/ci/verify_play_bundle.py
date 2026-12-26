"""Check the Play AAB and the plain XML dumped from it by bundletool."""

import argparse
import hashlib
import json
import re
import struct
from pathlib import Path
from xml.etree.ElementTree import ParseError
from zipfile import BadZipFile, ZipFile

from defusedxml.ElementTree import parse

from verify_apk import SOURCE_COMMIT_METADATA, apk_sha256, validate_play_id

ANDROID = "{http://schemas.android.com/apk/res/android}"
ABIS = {"arm64-v8a": (2, 183), "armeabi-v7a": (1, 40), "x86_64": (2, 62)}
MIN_ALIGNMENT = {abi: 4096 if abi == "armeabi-v7a" else 16384 for abi in ABIS}
LIBRARIES = {"libapp.so", "libflutter.so", "libsherpa-onnx-c-api.so", "libonnxruntime.so"}
OPTIONAL = {"android.hardware." + name for name in (
    "microphone", "camera", "camera.any", "camera.autofocus", "wifi", "touchscreen")}
VOICE = "base/assets/flutter_assets/assets/offline_voice/"
VOICE_MANIFEST = Path(__file__).resolve().parents[2] / "assets/offline_voice/manifest.json"


def check(condition, message):
    if not condition:
        raise ValueError(message)


def verify_manifest(path, package, commit, version, code, disposable):
    validate_play_id(package, disposable=disposable)
    root = parse(path, forbid_dtd=True).getroot()
    check(root.tag == "manifest" and root.get("package") == package, "Unexpected application ID")
    check(0 < code <= 2100000000 and root.get(ANDROID + "versionCode") == str(code)
          and version.strip() and root.get(ANDROID + "versionName") == version,
          "Unexpected release version")
    check(len(root.findall("uses-sdk")) == len(root.findall("application")) == 1,
          "Expected one SDK declaration and one application")
    sdk = root.find("uses-sdk")
    target = int(sdk.get(ANDROID + "targetSdkVersion", "0"))
    check(sdk.get(ANDROID + "minSdkVersion") == "24" and target >= 36
          and sdk.get(ANDROID + "maxSdkVersion") is None, "Unsupported Android SDK range")
    app = root.find("application")
    check(all(app.get(ANDROID + name, "false") == "false" for name in ("debuggable", "testOnly"))
          and app.get(ANDROID + "usesCleartextTraffic") == "false",
          "Unsafe release flags or cleartext enabled")
    commits = [node.get(ANDROID + "value") for node in app.findall("meta-data")
               if node.get(ANDROID + "name") == SOURCE_COMMIT_METADATA]
    check(re.fullmatch("[a-f0-9]{40}", commit) and commits == [commit], "Unexpected source commit")
    permissions = {node.get(ANDROID + "name", "") for node in root if node.tag.startswith("uses-permission")}
    audio = "android.permission.RECORD_AUDIO"
    receiver = package + ".DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"
    allowed = {audio, receiver, "android.permission.MODIFY_AUDIO_SETTINGS", "android.permission.WAKE_LOCK"}
    check(audio in permissions and permissions <= allowed, "Unexpected Play permissions")
    if receiver in permissions:
        levels = [node.get(ANDROID + "protectionLevel") for node in root.findall("permission")
                  if node.get(ANDROID + "name") == receiver]
        check(levels in (["signature"], ["0x00000002"], ["2"]), "Unsafe receiver permission")
    features = set()
    for node in root.iter("uses-feature"):
        name = node.get(ANDROID + "name", "")
        if name.startswith("android.hardware."):
            check(node.get(ANDROID + "required") == "false", "Required hardware limits device support")
            features.add(name)
    check(OPTIONAL <= features, "Missing optional hardware declaration")
    return {"package": package, "commit": commit, "version": version, "version_code": code,
            "min_sdk": 24, "target_sdk": target, "permissions": sorted(permissions),
            "optional_hardware": sorted(features), "debuggable": False, "cleartext": False}


def verify_elf(stream, size, abi, name):
    """Inspect every PT_LOAD, using the ELF class and machine for this ABI."""
    kind, machine = ABIS[abi]
    header = struct.Struct("<16sHHIIIIIHHHHHH" if kind == 1 else "<16sHHIQQQIHHHHHH")
    program = struct.Struct("<IIIIIIII" if kind == 1 else "<IIQQQQQQ")
    error = f"Invalid or misaligned ELF in {abi}/{name}"
    check(size >= header.size, error)
    fields = header.unpack(stream.read(header.size))
    check(fields[0][:7] == b"\x7fELF" + bytes((kind, 1, 1))
          and fields[1:4] == (3, machine, 1), error)
    offset, entry_size, count = fields[5], fields[9], fields[10]
    check(entry_size == program.size and header.size <= offset
          and offset + count * entry_size <= size, error)
    stream.seek(offset)
    loads = 0
    for _ in range(count):
        values = program.unpack(stream.read(entry_size))
        if values[0] != 1:
            continue
        loads += 1
        pos, address = values[1:3] if kind == 1 else values[2:4]
        file_size, memory_size = values[4:6] if kind == 1 else values[5:7]
        alignment = values[-1]
        check(file_size <= memory_size and pos + file_size <= size and alignment >= MIN_ALIGNMENT[abi]
              and alignment & (alignment - 1) == 0 and (address - pos) % alignment == 0, error)
    check(loads, error)


def inspect_archive(archive, libraries, prefix):
    seen = set()
    for info in archive.infolist():
        path = info.filename
        parts = path.rstrip("/").split("/")
        check(path not in seen and "\\" not in path and not {"", ".", ".."}.intersection(parts),
              "Ambiguous archive path")
        seen.add(path)
        lower = path.lower()
        check(not re.search(r"(^|/)(attachments|app_flutter|\.env[^/]*|key\.properties|tasksbox[^/]*)($|/)"
                            r"|\.(hivec?(?:\.before-.*)?|mtb|jks|keystore|p12|pfx|pem|key|sqlite3?|db|gguf)$", lower),
              "Possible private data or key material in artifact")
        if info.is_dir() or not path.endswith(".so"):
            continue
        match = re.fullmatch(prefix + r"lib/([^/]+)/([^/]+\.so)", path)
        check(match and match[1] in libraries, "Unexpected native library path or ABI")
        abi, name = match.groups()
        check(name not in libraries[abi], "Duplicate native library")
        with archive.open(info) as stream:
            verify_elf(stream, info.file_size, abi, name)
        libraries[abi].add(name)
    return seen


def require_libraries(libraries):
    for abi, names in libraries.items():
        check(LIBRARIES <= names, f"Missing native libraries for {abi}: {sorted(LIBRARIES - names)}")


def verify_split_libraries(apks, abi):
    """Validate the complete APK set delivered for one architecture."""
    check(abi in ABIS, "Unsupported split architecture")
    libraries = {abi: set()}
    for apk in apks:
        with ZipFile(apk) as archive:
            inspect_archive(archive, libraries, "")
    require_libraries(libraries)
    return sorted(libraries[abi])


def verify_bundle(aab, manifest, package, commit, version, code, disposable=False):
    result = verify_manifest(manifest, package, commit, version, code, disposable)
    libraries = {abi: set() for abi in ABIS}
    with ZipFile(aab) as archive:
        names = inspect_archive(archive, libraries, "base/")
        check("BundleConfig.pb" in names and {path for path in names if path.endswith("/manifest/AndroidManifest.xml")}
              == {"base/manifest/AndroidManifest.xml"}, "Expected a single base module")
        require_libraries(libraries)
        expected = VOICE_MANIFEST.read_bytes()
        check(archive.read(VOICE + "manifest.json") == expected, "Voice manifest mismatch")
        assets = json.loads(expected)["files"]
        contents = {name[len(VOICE):] for name in names if name.startswith(VOICE) and not name.endswith("/")}
        required = set(assets) | {"manifest.json"}
        check(required <= contents <= required | {"README.md", "WHISPER_LICENSE.txt"},
              "Unexpected voice asset inventory")
        for notice in contents - required:
            check(archive.read(VOICE + notice) == (VOICE_MANIFEST.parent / notice).read_bytes(),
                  "Voice documentation differs from source")
        for name, metadata in assets.items():
            with archive.open(VOICE + name) as stream:
                check(archive.getinfo(VOICE + name).file_size == metadata["bytes"]
                      and hashlib.file_digest(stream, "sha256").hexdigest() == metadata["sha256"],
                      "Voice asset verification failed")
    return {**result, "sha256": apk_sha256(aab), "manifest_sha256": apk_sha256(manifest),
            "abis": sorted(libraries), "libraries": {abi: sorted(names) for abi, names in libraries.items()},
            "elf_min_alignment": MIN_ALIGNMENT, "voice_assets": sorted(assets), "private_path_check": "passed"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name, kind in (("aab", Path), ("manifest", Path), ("package", str),
                       ("commit", str), ("version", str), ("code", int)):
        parser.add_argument("--" + name, required=True, type=kind)
    parser.add_argument("--disposable", action="store_true")
    args = parser.parse_args()
    try:
        report = verify_bundle(**vars(args))
    except (BadZipFile, ParseError, ValueError, OSError, KeyError, struct.error) as error:
        parser.error(str(error))
    print(json.dumps(report, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
