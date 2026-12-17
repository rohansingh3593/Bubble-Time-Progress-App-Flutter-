import json
import subprocess
import sys
from pathlib import Path

import pytest

from tool.check_magic_todo_coverage import BUSINESS_LOGIC


@pytest.mark.parametrize("branch, missing_file, expected", [
    ("1,0,0,1", False, 0), ("1,0,0,-", False, 1), ("", False, 2),
    ("1,0,0,-2", False, 2), ("1,0,0,1", True, 2),
])
def test_branch_gate_and_coverage_report(tmp_path, branch, missing_file, expected):
    lcov = tmp_path / "lcov.info"
    report = tmp_path / "report.json"
    records = [f"SF:{path}\nDA:1,1\n" + (f"BRDA:{branch}\n" if branch else "") + "end_of_record\n"
               for path in BUSINESS_LOGIC]
    if missing_file:
        records[0] = f"SF:{BUSINESS_LOGIC[0]}\nDA:1,1\nend_of_record\n"
    lcov.write_text("".join(records) + "SF:lib/screen.dart\nDA:1,0\nend_of_record\n", encoding="utf-8")
    checker = Path(__file__).parents[1] / "check_magic_todo_coverage.py"
    result = subprocess.run([sys.executable, str(checker), str(lcov), "--json", str(report)], check=False)
    assert result.returncode == expected
    if expected in (0, 1):
        coverage = json.loads(report.read_text(encoding="utf-8"))
        assert coverage["Magic Todo"]["line"]["percent"] == 100
        assert coverage["Application"]["line"]["total"] == len(BUSINESS_LOGIC) + 1
