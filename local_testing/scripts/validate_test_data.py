import argparse
import hashlib
import json
from collections import Counter, defaultdict
from datetime import date, timedelta
from pathlib import Path

ARTIFACTS = Path(__file__).resolve().parents[2] / "artifacts"
COUNTS = dict(tasks=115, magic_todo=35, subtasks=175, journals=65, rewards=25,
              productivity=95, categories=17, habits=20, instructions=25,
              settings=1, journey=17, mottos=11)


def check(condition, message):
    if not condition:
        raise ValueError(message)


def index(rows, field):
    result = {}
    for row in rows:
        key = row[field]
        check(isinstance(key, str) and key.strip() and key not in result, f"Missing or duplicate {field}: {key}")
        result[key] = row
    return result


def integer(value, start, end):
    return type(value) is int and start <= value <= end


def verify(data, anchor):
    tasks = index(data["tasks"], "id")
    magic = index(data["magic_todo"], "taskId")
    steps = index(data["subtasks"], "id")
    habits = index(data["habits"], "recurringSeriesId")
    categories = data["categories"]
    settings = data["settings"]
    delegates = settings["delegates"]
    check(isinstance(delegates, list) and len(delegates) == 6 and
          all(isinstance(name, str) and name and name == name.strip() for name in delegates),
          "Expected six nonempty delegate names")
    delegate_names = set(map(str.casefold, delegates))
    check(len(delegate_names) == len(delegates), "Duplicate delegate name")
    check(len(set(map(str.casefold, categories))) == len(categories), "Duplicate category")
    check(set(magic) <= set(tasks), "Magic Todo parent is missing")
    offsets = set()
    for task in tasks.values():
        key = task["id"]
        offset = (date.fromisoformat(task["dueDate"]) - anchor).days
        check(-90 <= offset <= 30, f"Out-of-range date: {key}")
        offsets.add(offset)
        check(task["category"] in categories, f"Unknown category: {key}")
        delegate = task["delegatedTo"]
        check(delegate is None or (isinstance(delegate, str) and delegate.casefold() in delegate_names),
              f"Unknown delegate: {key}")
        check(task["priority"] in ("High", "Medium", "Low"), f"Invalid priority: {key}")
        check(task["status"] in ("Not Started", "Completed", "Cancelled", "In Progress"), f"Invalid status: {key}")
        check(type(task["done"]) is bool and task["done"] == (task["status"] == "Completed"), f"Completion mismatch: {key}")
        check(not task["done"] or offset <= 0, f"Future completion: {key}")
        check(task["hourSlot"] is None or integer(task["hourSlot"], 0, 23), f"Invalid hour slot: {key}")
        check(integer(task["estimatedMinutes"], 0, 72000), f"Invalid duration: {key}")
        series = task["recurringSeriesId"]
        if task["repeatTask"]:
            check(series in habits and task["repeatFrequency"] in ("Daily", "Weekly", "Monthly", "Yearly"),
                  f"Invalid series: {key}")
        else:
            check(series is None and task["repeatFrequency"] is None, f"Nonrecurring task has series: {key}")
    check({-90, 0, 30} <= offsets, "Required due-date boundaries are missing")
    check({task["priority"] for task in tasks.values()} == {"High", "Medium", "Low"}, "Priority coverage is incomplete")
    check(any(task["status"] == "Not Started" and date.fromisoformat(task["dueDate"]) < anchor for task in tasks.values()),
          "No overdue pending task")
    for row in habits.values():
        task = tasks[row["taskId"]]
        check(task["recurringSeriesId"] == row["recurringSeriesId"] and task["task"] == row["name"] and
              task["repeatFrequency"] == row["repeatFrequency"] and task["routineEnabled"] == row["routineEnabled"],
              f"Routine mismatch: {task['id']}")

    children = defaultdict(set)
    for step in steps.values():
        step_id = step["id"]
        task_id = step["taskId"]
        check(task_id in magic and step["status"] in ("Completed", "Not Started", "Cancelled"), f"Invalid step: {step_id}")
        check(integer(step["minutes"], 1, 72000), f"Invalid step duration: {step_id}")
        done = step["status"] == "Completed"
        check(done == (step["completed_at"] is not None), f"Completion mismatch: {step_id}")
        check(step["actual_minutes"] is None or integer(step["actual_minutes"], 0, 72000), f"Invalid actual duration: {step_id}")
        if done:
            check(date.fromisoformat(step["completed_at"].split("T")[0]) <= anchor, f"Future step completion: {step_id}")
        chain = {step_id}
        parent = step["parent_id"]
        while parent is not None:
            check(parent in steps and steps[parent]["taskId"] == task_id and parent not in chain,
                  f"Invalid or cyclic parent: {step_id}")
            chain.add(parent)
            parent = steps[parent]["parent_id"]
        children[task_id].add(step_id)
    check(set(children) == set(magic), "Every Magic Todo requires steps")
    for task_id, row in magic.items():
        est = row["estimate"]
        check(integer(est["low"], 1, est["likely"]) and integer(est["high"], est["likely"], 72000) and
              est["assumptions"].strip() and est["uncertainty"].strip(), f"Invalid estimate: {task_id}")
        if tasks[task_id]["done"]:
            check(all(steps[key]["status"] == "Completed" for key in children[task_id]), f"Completed parent has open step: {task_id}")

    for key, row in index(data["journals"], "date").items():
        check(anchor-timedelta(days=90) <= date.fromisoformat(key) <= anchor, f"Invalid journal date: {key}")
        check(row["mood"] in ("Happy", "Good", "Neutral", "Sad", "Angry", "Anxious"), f"Invalid mood: {key}")
        check(integer(row["completedTasks"], 0, row["totalTasks"]) and integer(row["productivityScore"], 0, 100),
              f"Invalid journal score: {key}")

    for row in index(data["rewards"], "id").values():
        check(integer(row["targetAmountRupees"], 1, 2**31) and integer(row["savedAmountRupees"], 0, row["targetAmountRupees"]),
              f"Invalid reward balance: {row['id']}")
        achieved = row["savedAmountRupees"] == row["targetAmountRupees"]
        check(achieved == (row["status"] == "Achieved") == bool(row["completedAt"]), f"Reward status mismatch: {row['id']}")
    productivity_dates = {(anchor - timedelta(days=i)).isoformat() for i in range(COUNTS["productivity"])}
    check(set(index(data["productivity"], "date")) == productivity_dates, "Productivity window has gaps")
    by_name = {task["task"] for task in tasks.values()}
    phase_names = {(tasks[step["taskId"]]["task"], step["name"]) for step in steps.values()}
    for row in index(data["instructions"], "id").values():
        link, phase = row["linkedTask"], row["linkedPhase"]
        check(not link or link in by_name, f"Unknown instruction task: {row['id']}")
        check(not phase or (link, phase) in phase_names, f"Unknown instruction phase: {row['id']}")
        check(len(index(row["options"], "id")) > 0 and len(row["history"]) == 1,
              f"Instruction needs options and one seed history row: {row['id']}")
    for row in index(data["journey"], "id").values():
        check(row["relatedTaskName"] in by_name, f"Unknown Journey task: {row['id']}")
    mottos = index(data["mottos"], "id")
    for flag in ("pinned", "todaysMotto"):
        selected = [row for row in mottos.values() if row[flag] is True]
        check(len(selected) == 1 and selected[0].get("enabled", True) is True,
              f"Expected one active motto with {flag}")
    check(settings["cloudSyncEnabled"] is False and settings["profile"]["profilePhotoPath"] == "" and
          settings["profile"]["photoHistory"] == [], "Settings must remain offline and device-independent")
    return {"tasks_by_status": dict(Counter(task["status"] for task in tasks.values())),
            "reward_goals_by_status": dict(Counter(row["status"] for row in data["rewards"])),
            "nested_steps": sum(row["parent_id"] is not None for row in steps.values())}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--refresh-manifest", action="store_true", help="Validate edits and update recorded file hashes")
    args = parser.parse_args()
    folder = ARTIFACTS / "test_data"
    path = folder / "manifest.json"
    try:
        manifest = json.loads(path.read_bytes())
        check(manifest["schema"] == 1, "Unsupported fixture schema")
        anchor = date.fromisoformat(manifest["anchor"])
        data, records = {}, {}
        for name, count in COUNTS.items():
            filename = f"{name}.json"
            content = (folder / filename).read_bytes()
            data[name] = json.loads(content)
            actual = 1 if name == "settings" and isinstance(data[name], dict) else len(data[name])
            check(actual == count, f"Expected {count} {name}, found {actual}")
            records[filename] = {"count": actual, "sha256": hashlib.sha256(content).hexdigest()}
        details = verify(data, anchor)
        if args.refresh_manifest:
            manifest["files"] = records
            pending = path.with_suffix(".new")
            with pending.open("x", encoding="utf-8") as output:
                json.dump(manifest, output, indent=2)
                output.write("\n")
            pending.replace(path)
        else:
            check(manifest["files"] == records, "Fixture checksums differ. Review edits and use --refresh-manifest.")
        report = {"result": "PASS", "anchor": str(anchor), "counts": COUNTS, **details}
        report_path = ARTIFACTS / "reports" / "fixture-validation.json"
        check(report_path.resolve() == report_path, "Refusing a linked fixture validation report path")
        report_path.parent.mkdir(exist_ok=True)
        report_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    except (OSError, KeyError, TypeError, ValueError) as error:
        raise SystemExit(f"FAIL: {error}") from error
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
