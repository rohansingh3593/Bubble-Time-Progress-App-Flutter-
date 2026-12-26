"""Verify an APK before CI uses it, and report only public build metadata."""

import argparse
import hashlib
import json
import re
import subprocess
from pathlib import Path
from zipfile import BadZipFile, ZipFile


PRODUCTION_PACKAGE = "com.example.momentum"
SOURCE_COMMIT_METADATA = "com.example.momentum.SOURCE_COMMIT"


PLAY_FIXTURE = "org.momentumqa.playfixture"


def validate_play_id(package, *, disposable=False):
    if (not isinstance(package, str) or len(package) > 223
            or not re.fullmatch(r"[a-z][a-z0-9_]*(?:[.][a-z][a-z0-9_]*)+", package)
            or package.startswith("com.example.")
            or package.split(".")[-1] in {"dev", "profile", "recovery", "upgrade", "test"}
            or (package != PLAY_FIXTURE if disposable else package.startswith("org.momentumqa."))):
        raise ValueError("Unexpected Play application ID or QA collision")
    return package


def verify_play_base(apk, aapt, package, version, code, commit, apksigner, signer, *, disposable=False):
    """Check the master APK separately from its architecture and resource splits."""
    validate_play_id(package, disposable=disposable)
    verify_identity(apk, aapt, package, version, code, False)
    return {"package": package, "version": version, "version_code": int(code),
            "commit": verify_source_commit(apk, aapt, commit),
            "signer_sha256": verify_signer(apk, apksigner, signer), "sha256": apk_sha256(apk)}


def verify_signer(apk, apksigner, expected):
    if not re.fullmatch(r"[0-9a-fA-F]{64}", expected):
        raise ValueError("Expected signer must be a 64-digit SHA-256 fingerprint")
    output = subprocess.check_output([str(apksigner), "verify", "--print-certs", str(apk)], text=True)
    signers = re.findall(r"^Signer #\d+ certificate SHA-256 digest:\s*([0-9a-fA-F]{64})\s*$", output, re.M)
    if [signer.lower() for signer in signers] != [expected.lower()]:
        raise ValueError("APK must have exactly one signer matching the approved SHA-256 fingerprint")
    return signers[0].lower()


def verify_identity(apk, aapt, package, version, code, debuggable):
    badging = subprocess.check_output([str(aapt), "dump", "badging", str(apk)], text=True)
    actual = re.search(r"^package: name='([^']+)' versionCode='([^']+)' versionName='([^']+)'", badging, re.M)
    if not actual or actual.groups() != (package, str(code), version):
        raise ValueError(f"APK package or version differs from {package} {version}+{code}")
    if ("application-debuggable" in badging) != debuggable:
        raise ValueError("APK debuggable flag is inconsistent with the build type")
    return badging


def apk_sha256(apk):
    with apk.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def verify_source_commit(apk, aapt, commit):
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("Expected source commit must be a full lowercase Git SHA")
    tree = subprocess.check_output(
        [str(aapt), "dump", "xmltree", str(apk), "AndroidManifest.xml"], text=True,
    )
    matches = []
    for node in re.split(r"^[ \t]*E: ", tree, flags=re.M):
        if not node.startswith("meta-data "):
            continue
        if re.search(rf'^[ \t]*A: android:name\([^)]*\)="{re.escape(SOURCE_COMMIT_METADATA)}"', node, re.M):
            value = re.search(r'^[ \t]*A: android:value\([^)]*\)="([^"]+)"', node, re.M)
            matches.append(value[1] if value else None)
    if matches != [commit]:
        raise ValueError("APK source commit does not match the approved checkout")
    return commit


def verify_unsigned(apk, aapt, version, code, commit, expected_sha256=None):
    if expected_sha256 is not None and apk_sha256(apk) != expected_sha256:
        raise ValueError("Unsigned APK does not match the approved build checksum")
    try:
        with ZipFile(apk) as bundle:
            # APK v2/v3 signing blocks end immediately before the ZIP central directory.
            bundle.fp.seek(bundle.start_dir - 16)
            signed_block = bundle.fp.read(16) == b"APK Sig Block 42"
            signed_entries = any(re.fullmatch(r"META-INF/(?:[^/]+\.(?:SF|RSA|DSA|EC)|SIG-[^/]+)", entry, re.I)
                                 for entry in bundle.namelist())
            if signed_block or signed_entries:
                raise ValueError("Production build artifact must be unsigned")
        return verify(apk, aapt, True, version, code, commit=commit)
    except BadZipFile as error:
        raise ValueError("Invalid unsigned APK archive") from error


def verify_historical(apk, aapt, apksigner, version, code, signer, expected_sha256):
    digest = apk_sha256(apk)
    if not re.fullmatch(r"[0-9a-fA-F]{64}", expected_sha256) or digest != expected_sha256.lower():
        raise ValueError("Historical APK does not match the trusted distribution checksum")
    verify_identity(apk, aapt, PRODUCTION_PACKAGE, version, code, False)
    return {"application_id": PRODUCTION_PACKAGE, "version_name": version, "version_code": code,
            "signer_sha256": verify_signer(apk, apksigner, signer), "apk_sha256": digest}


def verify(apk, aapt, release, build_name=None, build_number=None, *, upgrade=False, commit=None,
           upgrade_emulator_only=False):
    if upgrade_emulator_only and (not upgrade or release):
        raise ValueError("Emulator-only verification requires the isolated upgrade flavor")
    if upgrade:
        package = PRODUCTION_PACKAGE + ".upgrade"
    else:
        package = PRODUCTION_PACKAGE if release else PRODUCTION_PACKAGE + ".dev"
    pubspec = Path("pubspec.yaml").read_text(encoding="utf-8")
    version, code = re.search(r"^version:\s*([^+\s]+)\+(\d+)$", pubspec, re.M).groups()
    version = build_name or version
    code = build_number or code
    if not (release or upgrade):
        version += "-dev"
    badging = verify_identity(apk, aapt, package, version, code, not (release or upgrade))
    if not re.search(r"^launchable-activity: name='com\.example\.momentum\.MainActivity'", badging, re.M):
        raise ValueError("Momentum launcher activity is missing")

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
        abis = ("x86_64",) if upgrade_emulator_only else ("arm64-v8a", "armeabi-v7a", "x86_64")
        libraries = ("libflutter.so", "libsherpa-onnx-c-api.so", "libonnxruntime.so")
        if release or upgrade:
            libraries += ("libapp.so",)
        missing = [f"lib/{abi}/{name}" for abi in abis for name in libraries
                   if f"lib/{abi}/{name}" not in names]
        if missing:
            raise ValueError("APK is missing required libraries: " + ", ".join(missing))

    report = {"package": package, "version": version, "version_code": int(code),
              "abis": abis, "sha256": apk_sha256(apk)}
    if commit is not None:
        report["commit"] = verify_source_commit(apk, aapt, commit)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    parser.add_argument("aapt", type=Path)
    build_type = parser.add_mutually_exclusive_group()
    build_type.add_argument("--play-base", metavar="APP_ID")
    build_type.add_argument("--release", action="store_true")
    build_type.add_argument("--upgrade", action="store_true")
    build_type.add_argument("--historical", action="store_true")
    parser.add_argument("--upgrade-emulator-only", action="store_true")
    parser.add_argument("--build-name")
    parser.add_argument("--build-number", type=int)
    parser.add_argument("--apksigner", type=Path)
    parser.add_argument("--signer-sha256")
    parser.add_argument("--apk-sha256")
    parser.add_argument("--commit")
    args = parser.parse_args()
    if bool(args.apksigner) != bool(args.signer_sha256):
        parser.error("Supply --apksigner and --signer-sha256 together")
    if args.upgrade_emulator_only and not args.upgrade:
        parser.error("--upgrade-emulator-only requires --upgrade")
    if (args.release or args.play_base) and not all((args.commit, args.build_name, args.build_number, args.apksigner)):
        parser.error("Production APK verification requires the approved commit, reserved version and signer")
    if args.historical and not all((args.build_name, args.build_number, args.apksigner, args.apk_sha256)):
        parser.error("Historical APK verification requires the trusted distribution version, signer and checksum")
    try:
        if args.play_base:
            report = verify_play_base(args.apk, args.aapt, args.play_base, args.build_name,
                                      args.build_number, args.commit, args.apksigner, args.signer_sha256)
        elif args.historical:
            report = verify_historical(args.apk, args.aapt, args.apksigner, args.build_name,
                                       args.build_number, args.signer_sha256, args.apk_sha256)
        else:
            report = verify(args.apk, args.aapt, args.release, args.build_name, args.build_number,
                            upgrade=args.upgrade, commit=args.commit, upgrade_emulator_only=args.upgrade_emulator_only)
            if args.apksigner:
                report["signer_sha256"] = verify_signer(args.apk, args.apksigner, args.signer_sha256)
    except (OSError, KeyError, ValueError, subprocess.CalledProcessError) as error:
        parser.error(str(error))
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
