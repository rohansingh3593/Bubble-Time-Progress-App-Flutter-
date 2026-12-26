"""Capture and review visible records from the original app, without modifying it."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import uuid
import xml.etree.ElementTree as ET

PACKAGE = "com.example.momentum"
SECTIONS = ("tasks", "journals", "rewards", "productivity", "instructions", "settings")
DEFAULT_ADB = Path(os.environ.get("LOCALAPPDATA", "")) / "Android/Sdk/platform-tools/adb.exe"

def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))

def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as f:
        tmp = Path(f.name)
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.write("\n")
    try:
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)

def adb(args, *parts):
    cmd = [args.adb]
    if args.serial:
        cmd += ["-s", args.serial]
    return subprocess.run(cmd + list(parts), check=True, capture_output=True, timeout=60).stdout

def visible_nodes(xml):
    if isinstance(xml, bytes):
        xml = xml.decode("utf-8-sig")
    if "<!DOCTYPE" in xml or "<!ENTITY" in xml:
        raise ValueError("Android UI captures must not contain a document type or entities.")
    nodes = []
    # The capture parser accepts UTF-8 with no DTD or entity declarations.
    for node in ET.fromstring(xml).iter("node"):  # nosec B314
        if node.get("package") != PACKAGE:
            continue
        fields = {k: node.get(k, "") for k in
                  ("text", "content-desc", "bounds", "class", "checked", "selected", "scrollable")}
        if fields["text"] or fields["content-desc"]:
            nodes.append(fields)
    if not nodes:
        raise ValueError("No readable Momentum nodes. Open the old app and dismiss overlays.")
    return nodes

def capture(args):
    if not args.serial:
        lines = adb(args, "devices").decode().splitlines()[1:]
        devices = [line.split()[0] for line in lines if len(line.split()) >= 2 and line.split()[1] == "device"]
        if len(devices) != 1:
            raise ValueError("Connect exactly one authorized device or specify --serial.")
        args.serial = devices[0]
    if args.serial.startswith("emulator-"):
        raise ValueError("Capture is intended for the original physical phone.")
    path = args.out / (args.section + ".json")
    doc = read(path) if path.exists() else {"schema": 1, "section": args.section, "captures": [], "records": []}
    if doc.get("section") != args.section or doc.get("schema") != 1:
        raise ValueError("Unexpected recovery file")
    remote = "/data/local/tmp/momentum-recovery-" + uuid.uuid4().hex + ".xml"
    try:
        adb(args, "shell", "uiautomator", "dump", remote)
        nodes = visible_nodes(adb(args, "exec-out", "cat", remote))
    finally:
        try:
            adb(args, "shell", "rm", "-f", remote)
        except (subprocess.SubprocessError, OSError):
            pass
    body = {"context": args.context, "nodes": nodes}
    ident = hashlib.sha256(json.dumps(body, sort_keys=True, ensure_ascii=False).encode()).hexdigest()
    if any(c["id"] == ident for c in doc["captures"]):
        print("Identical screen already captured; move to another screen/date manually.")
        return
    doc["captures"].append({"id": ident, **body})
    write(path, doc)
    print(f"Saved {len(nodes)} visible nodes to {path}; no app records modified.")

def init(args):
    for section in SECTIONS:
        path = args.out / (section + ".json")
        if not path.exists():
            write(path, {"schema": 1, "section": section, "captures": [], "records": []})
    print("Six local review files initialized.")

def reviewed_bundle(folder):
    result = {"schema": 1, "source": PACKAGE, "sections": {}}
    for section in SECTIONS:
        doc = read(folder / (section + ".json"))
        if doc.get("schema") != 1 or doc.get("section") != section:
            raise ValueError(f"Invalid section: {section}")
        evidence = {c["id"] for c in doc["captures"]}
        ids = set()
        for r in doc["records"]:
            ident = r.get("id")
            if not isinstance(ident, str) or not ident.strip() or ident in ids:
                raise ValueError(f"{section}: missing or duplicate record id")
            ids.add(ident)
            refs = r.get("evidence")
            if r.get("reviewed") is not True or not isinstance(refs, list) or not refs or any(ref not in evidence for ref in refs):
                raise ValueError(f"{section}: record {ident} must be reviewed against captured evidence")
        result["sections"][section] = doc["records"]
    return result

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--adb", default=str(DEFAULT_ADB) if DEFAULT_ADB.is_file() else "adb")
    p.add_argument("--serial")
    p.add_argument("--out", required=True, type=Path, help="Private folder outside repository")
    sub = p.add_subparsers(dest="command", required=True)
    sub.add_parser("init")
    c = sub.add_parser("capture")
    c.add_argument("section", choices=SECTIONS)
    c.add_argument("--context", required=True, help="Actual screen and visible date")
    sub.add_parser("bundle")
    args = p.parse_args()
    repo = Path(__file__).resolve().parents[2]
    args.out = args.out.resolve()
    if args.out == repo or repo in args.out.parents:
        p.error("Use a private output folder outside the Git repository")
    if args.command == "init":
        init(args)
    elif args.command == "capture":
        capture(args)
    else:
        payload = reviewed_bundle(args.out)
        write(args.out / "reviewed-import.json", payload)
        print("Reviewed record counts:", {k: len(v) for k, v in payload["sections"].items()})
        print("Bundle saved locally. Review missing screens before importing.")

if __name__ == "__main__":
    main()
