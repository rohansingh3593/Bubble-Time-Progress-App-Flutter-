"""Reserve Play version codes and pin verified bundle digests on the protected ledger.

The workflow runs the repository protection and approval checks before each
invocation. An entry records a build, never a claim of publication to Play.
"""

import argparse
import base64
import json
import os
import re
from http.client import HTTPException
from pathlib import Path
from urllib.parse import urlencode

from production_release import (BRANCH, MAX_CODE, GitHub, json_bytes, positive_id,
                                require, valid_hash, version_parts)
from verify_apk import validate_play_id


def digest(env, name):
    value = env[name].lower()
    require(valid_hash(value, 64), f"Invalid SHA-256 in {name}")
    return value


def identity(env):
    package = validate_play_id(env["MOMENTUM_PLAY_APPLICATION_ID"])
    return {"package": package, "upload_sha256": digest(env, "PLAY_UPLOAD_SHA256"),
            "app_signing_sha256": digest(env, "PLAY_APP_SIGNING_SHA256")}


def load(github, path, pins):
    info = github.request("GET", f"/contents/{path}?ref={BRANCH}", missing=True)
    if info is None:
        require(github.request("GET", f"/git/ref/heads/{BRANCH}", missing=True),
                "The protected Android ledger branch is required")
        query = urlencode({"sha": BRANCH, "path": path, "per_page": 1})
        require(github.request("GET", "/commits?" + query) == [],
                "Restore the missing Play ledger from its protected history")
        return {"schema": 1, "identity": pins, "releases": []}, None
    require(info["type"] == "file" and info["encoding"] == "base64" and valid_hash(info["sha"], 40),
            "Invalid Play ledger response")
    raw = base64.b64decode("".join(info["content"].split()), validate=True)
    ledger = json.loads(raw)
    require(json_bytes(ledger) == raw, "Noncanonical or ambiguous Play ledger")
    validate(ledger, pins)
    return ledger, info["sha"]


def validate(ledger, pins):
    require(isinstance(ledger, dict) and set(ledger) == {"schema", "identity", "releases"}
            and type(ledger["schema"]) is int and ledger["schema"] == 1 and ledger["identity"] == pins
            and isinstance(ledger["releases"], list) and ledger["releases"],
            "Invalid Play ledger or changed package or signing certificates")
    history = code = 0
    version = ()
    commits = set()
    hashes = set()
    rows = ledger["releases"]
    for index, row in enumerate(rows):
        keys = {"commit", "version", "code", "baseline", "state", "run_id"}
        state = row["state"]
        if state == "recorded":
            keys |= {"unsigned_sha256", "signed_sha256"}
            for name in ("unsigned_sha256", "signed_sha256"):
                value = row.get(name)
                require(valid_hash(value, 64) and value not in hashes, "Invalid or reused Play digest")
                hashes.add(value)
        else:
            require(state == ("reserved" if index == len(rows) - 1 else "superseded"),
                    "Invalid Play reservation state")
        require(set(row) == keys and positive_id(row["run_id"]) and valid_hash(row["commit"], 40)
                and row["commit"] not in commits, "Invalid Play reservation identity")
        require(type(row["baseline"]) is int and row["baseline"] >= history
                and type(row["code"]) is int and row["code"] == max(code, row["baseline"]) + 1
                and row["code"] <= MAX_CODE and version_parts(row["version"]) > version,
                "Invalid version history in Play ledger")
        history, code, version = row["baseline"], row["code"], version_parts(row["version"])
        commits.add(row["commit"])


def update(action, env, github):
    require(action in ("reserve", "check", "record"), "Unknown ledger action")
    commit, name = env["MOMENTUM_RELEASE_COMMIT"], env["MOMENTUM_RELEASE_VERSION_NAME"]
    require(env["GITHUB_EVENT_NAME"] == "workflow_dispatch" and env["GITHUB_REF"] == "refs/heads/main"
            and env["GITHUB_REF_PROTECTED"] == "true" and valid_hash(commit, 40)
            and env["GITHUB_SHA"] == commit, "Expected a dispatch from the exact protected main revision")
    version = version_parts(name)
    pins = identity(env)
    require(pins["upload_sha256"] != pins["app_signing_sha256"], "Use the distinct Play upload certificate")
    raw = env["PLAY_BASELINE_CODE"]
    require(re.fullmatch(r"0|[1-9][0-9]{0,9}", raw) and int(raw) <= MAX_CODE
            and env["PLAY_HISTORY"] == ("new" if raw == "0" else "existing"),
            "Confirm the highest external Play code or a new listing at zero")
    baseline = int(raw)
    run = int(env["GITHUB_RUN_ID"])
    require(positive_id(run), "Invalid GitHub run")
    supersede = env.get("PLAY_SUPERSEDE_COMMIT", "")
    path = f"play/{pins['package']}.json"
    ledger, sha = load(github, path, pins)
    before = json_bytes(ledger)
    rows = ledger["releases"]
    prior = rows[-1] if rows else None
    require(not prior or baseline >= prior["baseline"], "External Play history cannot decrease")
    if prior and prior["commit"] == commit:
        require(prior["version"] == name and prior["baseline"] == baseline,
                "Retry the exact reserved version and baseline")
        require(not supersede or len(rows) > 1 and rows[-2]["state"] == "superseded"
                and rows[-2]["commit"] == supersede, "Unexpected supersede request")
        entry = prior
        if action == "reserve":
            require(entry["state"] == "reserved", "A signed receipt already exists for this commit")
            # A fresh approved retry takes ownership of this exact reservation.
            entry["run_id"] = run
    else:
        require(action == "reserve", "No matching Play reservation")
        require(not prior or version > version_parts(prior["version"]), "Play version name must increase")
        if prior and prior["state"] == "reserved":
            require(supersede == prior["commit"], "Explicitly supersede the outstanding Play commit")
            prior["state"] = "superseded"
        else:
            require(not supersede, "No outstanding reservation to supersede")
        entry = {"commit": commit, "version": name, "code": max(baseline, prior["code"] if prior else 0) + 1,
                 "baseline": baseline, "state": "reserved", "run_id": run}
        rows.append(entry)

    if action == "check":
        require(entry["state"] == "reserved" and entry["run_id"] == run
                and env["MOMENTUM_RELEASE_VERSION_CODE"] == str(entry["code"]),
                "The reserved code is unavailable or this run does not own it")
    if action == "record":
        require(env["MOMENTUM_RELEASE_VERSION_CODE"] == str(entry["code"]), "Wrong Play code")
        receipt = {"unsigned_sha256": digest(env, "PLAY_UNSIGNED_SHA256"),
                   "signed_sha256": digest(env, "PLAY_SIGNED_SHA256")}
        if entry["state"] == "recorded":
            require(all(entry[k] == v for k, v in receipt.items()), "Play receipt differs from recorded digests")
        else:
            require(entry["run_id"] == run, "Another workflow owns this Play reservation")
            entry.update(receipt, state="recorded")

    validate(ledger, pins)
    github.require_current_default_tip("main", commit)
    data = json_bytes(ledger)
    if data != before:
        payload = {"branch": BRANCH, "message": f"Play {action} for {pins['package']} code {entry['code']}",
                   "content": base64.b64encode(data).decode("ascii")}
        if sha is not None:
            payload["sha"] = sha
        saved = github.request("PUT", f"/contents/{path}", payload=payload)["content"]["sha"]
        current, current_sha = load(github, path, pins)
        require(current_sha == saved and current == ledger, "Play ledger changed during verification")
    github.require_current_default_tip("main", commit)
    return entry["code"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("reserve", "check", "record"))
    action = parser.parse_args().action
    try:
        output = Path(os.environ["GITHUB_OUTPUT"]) if action == "reserve" else None
        code = update(action, os.environ, GitHub())
        if output:
            with output.open("a", encoding="utf-8") as stream:
                print(f"code={code}", file=stream)
    except (OSError, HTTPException, KeyError, TypeError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
