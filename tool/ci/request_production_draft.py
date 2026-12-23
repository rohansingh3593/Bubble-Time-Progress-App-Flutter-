"""Request a protected, stage-only Android release for a checked main merge."""

import base64
import json
import os
from http.client import HTTPException
from pathlib import Path, PurePosixPath

from production_release import (
    BRANCH, LEDGER, RELEASE_WORKFLOW, GitHub, positive_id, require, valid_hash, validate_ledger,
)


CHECKS_WORKFLOW = ".github/workflows/checks.yml"
RELEASE_API = f"/actions/workflows/{PurePosixPath(RELEASE_WORKFLOW).name}"
RELEASE_LABELS = {f"release:{bump}": bump for bump in ("patch", "minor", "major")}
ACTIVE_STATUSES = ("queued", "in_progress", "requested", "waiting", "pending")


def matches_merge(pr, commit):
    return (pr["base"]["ref"] == "main" and pr["merge_commit_sha"] == commit
            and bool(pr.get("merged_at")))


def selected_bump(pr):
    selected = RELEASE_LABELS.keys() & {label["name"] for label in pr["labels"]}
    require(len(selected) <= 1, f"PR #{pr['number']} needs exactly one release bump label")
    return RELEASE_LABELS[selected.pop()] if selected else None


def validate_merge_request(github, commit, pr_number, bump):
    require(valid_hash(commit, 40) and positive_id(pr_number), "Invalid production merge request")
    pr = github.request("GET", f"/pulls/{pr_number}")
    require(pr["number"] == pr_number and pr["state"] == "closed" and pr["merged"] is True
            and matches_merge(pr, commit),
            f"PR #{pr_number} must be the exact merge into main for {commit}")
    require(bump in RELEASE_LABELS.values() and selected_bump(pr) == bump,
            f"PR #{pr_number} must have the release:{bump} label as its sole release bump")
    reviewers = (pr["user"]["id"], pr["merged_by"]["id"])
    require(all(positive_id(reviewer) for reviewer in reviewers),
            f"PR #{pr_number} is missing the author or merger identity")
    return reviewers


def request_draft(github, commit):
    require(valid_hash(commit, 40), "Expected a full checked main commit SHA")
    head = github.request("GET", "/git/ref/heads/main")["object"]["sha"]
    if head != commit:
        print(f"Skipping {commit}. Main has advanced to {head}.")
        return

    associated = github.request("GET", f"/commits/{commit}/pulls?per_page=100")
    merges = [pr for pr in associated if matches_merge(pr, commit)]
    require(len(merges) <= 1, f"More than one merged PR matches {commit}")
    if not merges:
        print(f"Skipping {commit}. No merged pull request matched this main commit.")
        return

    pr_number = merges[0]["number"]
    bump = selected_bump(merges[0])
    if bump is None:
        print(f"Skipping PR #{pr_number}. Add release:patch, release:minor, or release:major to request a draft.")
        return
    validate_merge_request(github, commit, pr_number, bump)

    info = github.request("GET", f"/contents/{LEDGER}?ref={BRANCH}", missing=True)
    if info is not None:
        ledger = json.loads(base64.b64decode(info["content"]))
        validate_ledger(ledger, ledger["baseline"])
        for entry in ledger["releases"]:
            if entry["commit"] == commit or entry["state"] == "reserved":
                print(f"Skipping PR #{pr_number}. The ledger already has {entry['tag']} ({entry['state']}).")
                return

    for status in ACTIVE_STATUSES:
        active = github.request("GET", f"{RELEASE_API}/runs?status={status}&per_page=1")["workflow_runs"]
        if active:
            print(f"Skipping PR #{pr_number}. Production run {active[0]['id']} is {status}.")
            return

    github.request("POST", f"{RELEASE_API}/dispatches", payload={
        "ref": "main",
        "inputs": {
            "commit": commit,
            "bump": bump,
            "merge_pr": str(pr_number),
            "stage_only": "true",
            "verify_only": "false",
        },
    })
    print(f"Requested the {bump} production draft for PR #{pr_number} at {commit}.")


def checked_commit(event, repository):
    run = event["workflow_run"]
    require(event["action"] == "completed" and event["workflow"]["path"] == CHECKS_WORKFLOW
            and event["repository"]["default_branch"] == "main" and run["head_branch"] == "main"
            and run["head_repository"]["full_name"] == repository
            and run["event"] == "push" and run["conclusion"] == "success",
            "Expected successful repository checks for a push to this repository's main branch")
    return run["head_sha"]


def main():
    require(os.environ["GITHUB_EVENT_NAME"] == "workflow_run" and os.environ["GITHUB_REF"] == "refs/heads/main"
            and os.environ["GITHUB_REF_PROTECTED"] == "true", "Expected a workflow run on protected main")
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text(encoding="utf-8"))
    request_draft(GitHub(), checked_commit(event, os.environ["GITHUB_REPOSITORY"]))


if __name__ == "__main__":
    try:
        main()
    except (HTTPException, KeyError, OSError, TypeError, ValueError) as exc:
        raise SystemExit(f"Production draft request failed. {exc}") from exc
