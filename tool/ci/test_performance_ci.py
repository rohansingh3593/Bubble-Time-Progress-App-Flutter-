import unittest
from unittest.mock import patch

from check_scope import scope
from report_performance import compare


class PerformanceScopeTest(unittest.TestCase):
    @patch("check_scope.subprocess.check_output")
    def test_performance_sensitive_pull_request_and_push(self, git_diff):
        git_diff.return_value = "lib/services/hive_service.dart\0"
        pull_request = scope("pull_request", {"pull_request": {"base": {"sha": "base"}}}, "")
        push = scope("push", {"before": "previous"}, "")
        self.assertTrue(pull_request["performance"])
        self.assertTrue(push["performance"])
        self.assertFalse(push["android"])
        self.assertEqual(git_diff.call_args.args[0][-3:], ["previous", "HEAD", "--"])

    @patch("check_scope.subprocess.check_output", return_value="docs/architecture.md\0")
    def test_documentation_only_pull_request(self, _):
        jobs = scope("pull_request", {"pull_request": {"base": {"sha": "base"}}}, "")
        self.assertFalse(jobs["performance"])


class PerformanceComparisonTest(unittest.TestCase):
    def report(self, median, p95, mode="flutter-tester"):
        return {
            "environment": {"os": "Windows", "architecture": "x64", "processor": "fixture-cpu",
                            "build_mode": mode, "flutter": "3.50.3", "dart": "3.14.3", "fixture": "tasks",
                            "network": "offline", "storage_warmups": 3, "speech_warmups": 0},
            "metrics": {"100:task_history_read": {"samples_us": [median, p95],
                                                  "median_us": median, "p95_us": p95}},
        }

    def test_budget_discards_tail_only_and_small_absolute_shifts(self):
        baseline = self.report(100, 200)
        self.assertEqual(compare(self.report(110, 800), baseline), [])
        self.assertEqual(compare(self.report(300, 400), baseline), [])
        self.assertEqual(compare(self.report(700, 800), baseline), ["100:task_history_read"])

    def test_comparison_refuses_mismatched_build_modes(self):
        with self.assertRaisesRegex(ValueError, "matching hosts"):
            compare(self.report(100, 200, mode="profile"), self.report(100, 200))


if __name__ == "__main__":
    unittest.main()
