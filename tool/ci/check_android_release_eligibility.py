"""Authorize the selected ref and confirm GitHub's production environment gates."""

import os
from http.client import HTTPException

from production_release import BRANCH, GitHub, require, valid_hash


GITHUB_ACTIONS_APP_ID = 15368
PRODUCTION_TAG_RULES = {"creation", "update", "deletion"}


def validate_selection(env):
    commit = env.get("REQUESTED_COMMIT")
    require(
        env.get("GITHUB_EVENT_NAME") == "workflow_dispatch"
        and env.get("DEFAULT_BRANCH") == "main"
        and env.get("GITHUB_REF") == "refs/heads/main"
        and env.get("GITHUB_REF_PROTECTED") == "true"
        and valid_hash(commit, 40)
        and (commit == env.get("GITHUB_SHA") or (env.get("STAGE_ONLY") == "false" and env.get("VERIFY_ONLY") == "false")),
        "Dispatch from protected main and enter the full reviewed commit SHA.",
    )


def validate_protections(github):
    rules = github.request("GET", "/rules/branches/main")
    require(
        any(rule["type"] == "pull_request"
            and rule["parameters"]["required_approving_review_count"] >= 1
            and rule["parameters"]["dismiss_stale_reviews_on_push"] is True
            for rule in rules),
        "Main must require PR approval and dismiss stale approvals in an active ruleset.",
    )
    require(
        any(rule["type"] == "required_status_checks"
            and rule["parameters"]["strict_required_status_checks_policy"] is True
            and any(check["context"] == "Repository quality gate" and check.get("integration_id") == GITHUB_ACTIONS_APP_ID
                    for check in rule["parameters"]["required_status_checks"])
            for rule in rules),
        "Main must require the up-to-date Repository quality gate status from GitHub Actions.",
    )
    require({"deletion", "non_fast_forward"} <= {rule["type"] for rule in rules},
            "Main requires active deletion and force-push restrictions.")
    ledger_rules = github.request("GET", f"/rules/branches/{BRANCH}")
    require({"update", "deletion", "non_fast_forward"} <= {rule["type"] for rule in ledger_rules},
            f"{BRANCH} requires active update, deletion, and force-push restrictions.")
    validate_tag_protections(github)
    environment = github.request("GET", "/environments/production")
    require(
        environment.get("can_admins_bypass") is False
        and (environment.get("deployment_branch_policy") or {}).get("custom_branch_policies") is True
        and any(rule["type"] == "required_reviewers"
                and rule["prevent_self_review"] is True and rule["reviewers"]
                for rule in environment["protection_rules"]),
        "Production must require independent reviewers and disallow administrative bypass.",
    )
    policies = github.request("GET", "/environments/production/deployment-branch-policies")
    require(
        policies["total_count"] == 1
        and [(item["type"], item["name"]) for item in policies["branch_policies"]] == [("branch", "main")],
        "Production deployment must be restricted to the main branch only.",
    )


def validate_tag_protections(github):
    rules = set()
    page = 1
    while True:
        summaries = github.request("GET", f"/rulesets?targets=tag&per_page=100&page={page}")
        for summary in summaries:
            if summary["enforcement"] != "active" or summary.get("target", "tag") != "tag":
                continue
            ruleset = github.request("GET", f"/rulesets/{summary['id']}")
            conditions = (ruleset.get("conditions") or {}).get("ref_name") or {}
            if (ruleset["target"] == "tag" and ruleset["enforcement"] == "active" and not conditions.get("exclude")
                    and {"refs/tags/android-v*", "~ALL"}.intersection(conditions.get("include", []))):
                rules.update(rule["type"] for rule in ruleset["rules"])
        if PRODUCTION_TAG_RULES <= rules:
            return
        if len(summaries) < 100:
            raise ValueError("Android release tags require active creation, update, and deletion restrictions.")
        page += 1


if __name__ == "__main__":
    try:
        validate_selection(os.environ)
        validate_protections(GitHub())
    except ValueError as error:
        raise SystemExit(str(error)) from None
    except (HTTPException, OSError, TypeError, KeyError):
        raise SystemExit("Could not verify production deployment protections.") from None
