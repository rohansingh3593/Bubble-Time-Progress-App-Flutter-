#!/usr/bin/env bash
# Verify locally generated delivery splits. The temporary signer is never a Play signing key.
set -euo pipefail
umask 077

if [[ $# != 3 || ! -f $1 || ! -f $2 ]]; then
  echo "Usage: bash tool/ci/play_splits.sh AAB BUNDLETOOL_JAR OUT_DIR" >&2
  exit 2
fi
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/momentum-splits.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM

# Restrict all child tools to public build metadata. Neither the upload keystore
# nor the developer's usual Android debug keystore is used in this check.
env -i PATH="$PATH" HOME="$work" TMPDIR="$work" LANG=C.UTF-8 \
  JAVA_HOME="${JAVA_HOME:-}" ANDROID_HOME="${ANDROID_HOME:?}" \
  MOMENTUM_PLAY_SMOKE="${MOMENTUM_PLAY_SMOKE:-}" \
  MOMENTUM_PLAY_MODE="${MOMENTUM_PLAY_MODE:?}" \
  MOMENTUM_PLAY_APPLICATION_ID="${MOMENTUM_PLAY_APPLICATION_ID:?}" \
  MOMENTUM_RELEASE_VERSION_NAME="${MOMENTUM_RELEASE_VERSION_NAME:?}" \
  MOMENTUM_RELEASE_VERSION_CODE="${MOMENTUM_RELEASE_VERSION_CODE:?}" \
  MOMENTUM_RELEASE_COMMIT="${MOMENTUM_RELEASE_COMMIT:?}" \
  python3 -IB - "$(dirname -- "${BASH_SOURCE[0]}")" "$1" "$2" "$3" <<'PY'
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import sys
from zipfile import ZipFile

sys.path.insert(0, str(Path(sys.argv[1]).resolve()))
import verify_apk
from verify_play_bundle import verify_split_libraries

bundle, jar, out = map(Path, sys.argv[2:])
work = Path(os.environ["TMPDIR"])
tools = Path(os.environ["ANDROID_HOME"]) / "build-tools/36.0.0"
mode = os.environ["MOMENTUM_PLAY_MODE"]
if mode not in ("disposable", "confirmed"):
    raise SystemExit("Unknown Play verification mode")
disposable = mode == "disposable"
package = verify_apk.validate_play_id(os.environ["MOMENTUM_PLAY_APPLICATION_ID"], disposable=disposable)
version = os.environ["MOMENTUM_RELEASE_VERSION_NAME"]
code = os.environ["MOMENTUM_RELEASE_VERSION_CODE"]
commit = os.environ["MOMENTUM_RELEASE_COMMIT"]

password = work / "password"
password.write_text(secrets.token_hex(32) + "\n", encoding="ascii")
store = work / "local-qa.p12"
key = ["-keystore", store, "-storetype", "PKCS12", "-storepass:file", password, "-alias", "local-qa"]
subprocess.run(["keytool", "-genkeypair", *key, "-keyalg", "RSA", "-keysize", "2048",
                "-dname", "CN=Temporary split QA", "-validity", "2", "-noprompt"], check=True)
signer = hashlib.sha256(subprocess.check_output(["keytool", "-exportcert", *key])).hexdigest()
bundletool = ["java", f"-Djava.io.tmpdir={work}", f"-Duser.home={work}", "-jar", jar]
results = []

for abi in ("arm64-v8a", "armeabi-v7a", "x86_64"):
    target = work / abi
    target.mkdir()
    spec = target / "device.json"
    spec.write_text(json.dumps({"supportedAbis": [abi], "supportedLocales": ["en-US"],
                                "screenDensity": 480, "sdkVersion": 35}), encoding="utf-8")
    archive = target / "device.apks"
    device = f"--device-spec={spec}"
    subprocess.run([*bundletool, "build-apks", f"--bundle={bundle}", f"--output={archive}", device,
                    f"--ks={store}", "--ks-key-alias=local-qa", f"--ks-pass=file:{password}",
                    f"--key-pass=file:{password}"], check=True)

    # Use bundletool's download estimate, not the size of the .apks ZIP.
    sizes = subprocess.check_output([*bundletool, "get-size", "total", f"--apks={archive}", device], text=True)
    rows = re.findall(r"^([0-9]+),([0-9]+)$", sizes, re.M)
    if len(rows) != 1 or not 0 < int(rows[0][0]) <= int(rows[0][1]):
        raise SystemExit(f"{abi}: ambiguous compressed download size")
    compressed = int(rows[0][1])
    print(f"{abi}: estimated compressed download {compressed:,} bytes", flush=True)
    # Play Console app size limits, support answer 9859372. This app has
    # one base module. Reconfirm the exact size in the Console after upload.
    if compressed > 500_000_000:
        raise SystemExit(f"{abi}: compressed base module exceeds 500 MB")
    if compressed > 200_000_000:
        print(f"::warning::{abi}: large download. Check mobile data impact in Play Console.")

    apks = []
    base = None
    with ZipFile(archive) as container:
        entries = [entry for entry in container.infolist() if entry.filename.endswith(".apk")]
        names = [entry.filename for entry in entries]
        if (len(names) < 2 or len(set(names)) != len(names) or "splits/base-master.apk" not in names
                or any(not re.fullmatch(r"splits/[^/]+\.apk", name) for name in names)):
            raise SystemExit(f"{abi}: missing or ambiguous split APK set")
        for index, entry in enumerate(entries):
            apk = target / f"{index}.apk"
            with container.open(entry) as source, apk.open("xb") as destination:
                shutil.copyfileobj(source, destination)
            subprocess.run([tools / "zipalign", "-c", "-P", "16", "4", apk], check=True)
            if entry.filename == "splits/base-master.apk":
                base = verify_apk.verify_play_base(apk, tools / "aapt", package, version, code, commit,
                                                   tools / "apksigner", signer, disposable=disposable)
            else:
                verify_apk.verify_signer(apk, tools / "apksigner", signer)
            apks.append(apk)
    libraries = verify_split_libraries(apks, abi)
    # Pass only the verified x86_64 APKs to this same ephemeral runner. Never
    # stage a protected artifact here or upload any of these files.
    if disposable and abi == "x86_64" and os.environ["MOMENTUM_PLAY_SMOKE"] == "1":
        stage = work.parent / "momentum-play-smoke"
        stage.mkdir(mode=0o700)
        for apk in apks:
            shutil.copyfile(apk, stage / apk.name)
    results.append({"abi": abi, "apk_sha256": [verify_apk.apk_sha256(apk) for apk in apks], "apk_count": len(apks), "compressed_bytes": compressed,
                    "large_mobile_download": compressed > 200_000_000,
                    "libraries": libraries, "base_sha256": base["sha256"]})

report = {"package": package, "version": version, "version_code": int(code), "commit": commit,
          "aab_sha256": verify_apk.apk_sha256(bundle), "temporary_qa_signer_sha256": signer,
          "mode": mode, "zipalign_page_kb": 16, "devices": results}
out.mkdir(exist_ok=True, parents=True)
(out / "play-splits.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
PY
