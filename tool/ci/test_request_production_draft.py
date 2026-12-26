import base64
import copy
import json
import unittest
from unittest.mock import Mock, call

from request_production_draft import (
    ACTIVE_STATUSES, CHECKS_WORKFLOW, RELEASE_API, checked_commit, request_draft, validate_merge_request,
)


COMMIT = "b" * 40
OTHER_COMMIT = "c" * 40
REPO = "owner/momentum"


def pull_request(*labels):
    return {
        "number": 42,
        "state": "closed",
        "merged": True,
        "merged_at": "2026-12-23T00:00:00Z",
        "merge_commit_sha": COMMIT,
        "base": {"ref": "main"},
        "labels": [{"name": label} for label in labels],
        "user": {"id": 123},
        "merged_by": {"id": 456},
    }


class RequestDraftTest(unittest.TestCase):
    def setUp(self):
        self.github = Mock()
        self.pr = pull_request("release:minor", "enhancement")
        self.prefix = [{"object": {"sha": COMMIT}}, [self.pr], self.pr]

    def test_dispatches_only_stage_mode_for_each_explicit_bump(self):
        for bump in ("patch", "minor", "major"):
            with self.subTest(bump=bump):
                self.github.reset_mock()
                self.pr["labels"][0]["name"] = f"release:{bump}"
                self.github.request.side_effect = [*self.prefix, None, *(
                    {"workflow_runs": []} for _ in ACTIVE_STATUSES
                ), None]
                request_draft(self.github, COMMIT)
                self.assertEqual(self.github.request.call_args_list[-1], call(
                    "POST", f"{RELEASE_API}/dispatches", payload={
                        "ref": "main", "inputs": {
                            "commit": COMMIT, "bump": bump, "merge_pr": "42",
                            "stage_only": "true", "verify_only": "false",
                        },
                    },
                ))

    def test_newer_main_tip_skips_old_results(self):
        self.github.request.return_value = {"object": {"sha": OTHER_COMMIT}}
        request_draft(self.github, COMMIT)
        self.github.request.assert_called_once_with("GET", "/git/ref/heads/main")

    def test_direct_push_or_unlabeled_merge_skips_staging(self):
        for associated in ([], [pull_request("enhancement")]):
            with self.subTest(associated=associated):
                self.github.reset_mock()
                self.github.request.side_effect = [self.prefix[0], associated]
                request_draft(self.github, COMMIT)
                self.assertEqual(self.github.request.call_count, 2)

    def test_conflicting_labels_require_an_explicit_selection(self):
        self.github.request.side_effect = [self.prefix[0], [pull_request("release:minor", "release:patch")]]
        with self.assertRaisesRegex(ValueError, "exactly one release bump label"):
            request_draft(self.github, COMMIT)

    def test_validates_the_exact_authoritative_pr_and_reviewer_identities(self):
        self.github.request.return_value = self.pr
        self.assertEqual(validate_merge_request(self.github, COMMIT, 42, "minor"), (123, 456))
        with self.assertRaisesRegex(ValueError, "exact merge into main"):
            validate_merge_request(self.github, OTHER_COMMIT, 42, "minor")
        with self.assertRaisesRegex(ValueError, "sole release bump"):
            validate_merge_request(self.github, COMMIT, 42, "patch")
        self.pr["state"] = "open"
        with self.assertRaisesRegex(ValueError, "exact merge into main"):
            validate_merge_request(self.github, COMMIT, 42, "minor")
        self.pr["state"] = "closed"
        self.pr["merged_by"]["id"] = 0
        with self.assertRaisesRegex(ValueError, "missing the author or merger"):
            validate_merge_request(self.github, COMMIT, 42, "minor")

    def test_outstanding_reservation_and_previously_allocated_commit_are_skipped(self):
        for state, commit in (("reserved", OTHER_COMMIT), ("published", COMMIT)):
            with self.subTest(state=state):
                self.github.reset_mock()
                ledger = {
                    "schema": 1, "baseline": {"version": "1.0.0", "code": 10}, "releases": [{
                        "commit": commit, "version": "1.0.1", "code": 11, "tag": "android-v1.0.1",
                        "state": state, "apk_sha256": "d" * 64, "release_id": 1234,
                    }],
                }
                self.github.request.side_effect = [*self.prefix, {
                    "content": base64.b64encode(json.dumps(ledger).encode()).decode(),
                }]
                request_draft(self.github, COMMIT)
                self.assertEqual(self.github.request.call_count, 4)

    def test_skips_when_production_run_is_waiting_for_approval(self):
        self.github.request.side_effect = [*self.prefix, None, *(
            {"workflow_runs": []} for _ in range(ACTIVE_STATUSES.index("waiting"))
        ), {"workflow_runs": [{"id": 1001}]}]
        request_draft(self.github, COMMIT)
        self.github.request.assert_called_with("GET", f"{RELEASE_API}/runs?status=waiting&per_page=1")

    def test_only_a_successful_main_push_from_the_checks_workflow_is_accepted(self):
        event = {
            "action": "completed",
            "workflow": {"path": CHECKS_WORKFLOW},
            "repository": {"default_branch": "main"},
            "workflow_run": {
                "head_branch": "main", "head_repository": {"full_name": REPO}, "event": "push",
                "conclusion": "success", "head_sha": COMMIT,
            },
        }
        self.assertEqual(checked_commit(event, REPO), COMMIT)
        for field, value in (("event", "pull_request"), ("event", "workflow_dispatch"),
                             ("head_branch", "develop"), ("head_repository", {"full_name": "fork/app"}),
                             ("conclusion", "failure")):
            with self.subTest(field=field, value=value):
                changed = copy.deepcopy(event)
                changed["workflow_run"][field] = value
                with self.assertRaisesRegex(ValueError, "successful repository checks"):
                    checked_commit(changed, REPO)


if __name__ == "__main__":
    unittest.main()
