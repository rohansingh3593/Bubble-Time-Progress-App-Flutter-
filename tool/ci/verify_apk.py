"""Verify an APK before CI uses it, and report only public build metadata."""

import argparse
import hashlib
import json
import re
import subprocess
from pathlib import Path
from zipfile import ZipFile


def verify_signer(apk, apksigner, expected):
    if not re.fullmatch(r"[0-9a-fA-F]{64}", expected):
        raise ValueError("Expected signer must be a 64-digit SHA-256 fingerprint")
    output = subprocess.check_output([str(apksigner), "verify", "--print-certs", str(apk)], text=True)
    signers = re.findall(r"^Signer #\d+ certificate SHA-256 digest:\s*([0-9a-fA-F]{64})\s*$", output, re.M)
    if [signer.lower() for signer in signers] != [expected.lower()]:
        raise ValueError("APK must have exactly one signer matching the approved SHA-256 fingerprint")
    return signers[0].lower()


def verify(apk, aapt, release, build_name=None, build_number=None, *, upgrade=False):
    if upgrade:
        package = "com.example.momentum.upgrade"
    else:
        package = "com.example.momentum" if release else "com.example.momentum.dev"
    pubspec = Path("pubspec.yaml").read_text(encoding="utf-8")
    version, code = re.search(r"^version:\s*([^+\s]+)\+(\d+)$", pubspec, re.M).groups()
    version = build_name or version
    code = str(build_number or code)
    if not (release or upgrade):
        version += "-dev"
    badging = subprocess.check_output([str(aapt), "dump", "badging", str(apk)], text=True)
    actual = re.search(r"^package: name='([^']+)' versionCode='([^']+)' versionName='([^']+)'", badging, re.M)
    if not actual or actual.groups() != (package, code, version):
        raise ValueError(f"APK package or version differs from {package} {version}+{code}")
    if not re.search(r"^launchable-activity: name='com\.example\.momentum\.MainActivity'", badging, re.M):
        raise ValueError("Momentum launcher activity is missing")
    if ("application-debuggable" in badging) == (release or upgrade):
        raise ValueError("APK debuggable flag is inconsistent with the build type")

    manifest = Path("assets/offline_voice/manifest.json").read_bytes()
    with ZipFile(apk) as bundle:
        names = set(bundle.namelist())
        assets = "assets/flutter_assets/assets/offline_voice/"
        if bundle.read(assets + "manifest.json") != manifest:
            raise ValueError("APK voice manifest differs from the tracked source")
        for name, expected in json.loads(manifest)["files"].items():
            with bundle.open(assets + name) as stream:
                size = bundle.getinfo(assets + name).file_size
                if size != expected["bytes"] or hashlib.file_digest(stream, "sha256").hexdigest() != expected["sha256"]:
                    raise ValueError(f"APK voice asset failed verification: {name}")
        abis = ("arm64-v8a", "armeabi-v7a", "x86_64")
        libraries = ("libflutter.so", "libsherpa-onnx-c-api.so", "libonnxruntime.so")
        if release or upgrade:
            libraries += ("libapp.so",)
        missing = [f"lib/{abi}/{name}" for abi in abis for name in libraries
                   if f"lib/{abi}/{name}" not in names]
        if missing:
            raise ValueError("APK is missing required libraries: " + ", ".join(missing))

    with apk.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    return {"package": package, "version": version, "version_code": int(code),
            "abis": abis, "sha256": digest}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    parser.add_argument("aapt", type=Path)
    build_type = parser.add_mutually_exclusive_group()
    build_type.add_argument("--release", action="store_true")
    build_type.add_argument("--upgrade", action="store_true")
    parser.add_argument("--build-name")
    parser.add_argument("--build-number", type=int)
    parser.add_argument("--apksigner", type=Path)
    parser.add_argument("--signer-sha256")
    args = parser.parse_args()
    if bool(args.apksigner) != bool(args.signer_sha256):
        parser.error("Supply --apksigner and --signer-sha256 together")
    try:
        report = verify(args.apk, args.aapt, args.release, args.build_name, args.build_number,
                        upgrade=args.upgrade)
        if args.apksigner:
            report["signer_sha256"] = verify_signer(args.apk, args.apksigner, args.signer_sha256)
    except (OSError, KeyError, ValueError, subprocess.CalledProcessError) as error:
        parser.error(str(error))
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
