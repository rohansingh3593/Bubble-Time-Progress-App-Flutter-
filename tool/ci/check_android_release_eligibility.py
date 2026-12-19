"""Authorize the selected ref and confirm GitHub's production environment gates."""

import os
from http.client import HTTPException

from production_release import GitHub, require, valid_hash


def validate_selection(env):
    commit = env.get("REQUESTED_COMMIT")
    require(
        env.get("GITHUB_EVENT_NAME") == "workflow_dispatch"
        and env.get("DEFAULT_BRANCH") == "main"
        and env.get("GITHUB_REF") == "refs/heads/main"
        and env.get("GITHUB_REF_PROTECTED") == "true"
        and valid_hash(commit, 40)
        and commit == env.get("GITHUB_SHA"),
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


if __name__ == "__main__":
    try:
        validate_selection(os.environ)
        validate_protections(GitHub())
    except ValueError as error:
        raise SystemExit(str(error)) from None
    except (HTTPException, OSError, TypeError, KeyError):
        raise SystemExit("Could not verify production deployment protections.") from None
