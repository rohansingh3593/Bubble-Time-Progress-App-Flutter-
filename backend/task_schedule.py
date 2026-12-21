"""Task schedule validation and normalization shared by REST mutations."""

import re
from datetime import datetime
from typing import Any

from fastapi import HTTPException, status

TIME_PATTERN = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")
DATE_PATTERN = re.compile(
    r"^\d{4}-\d{2}-\d{2}(?:[T ](?:[01]\d|2[0-3]):[0-5]\d"
    r"(?::[0-5]\d(?:\.\d{1,6})?)?(?:Z|[+-](?:[01]\d|2[0-3]):?[0-5]\d)?)?$"
)
SCHEDULE_FIELDS = {"due_date", "start_time", "end_time", "estimated_minutes"}


def validate_schedule(task_data: dict[str, Any]) -> None:
    for field_name in ("start_time", "end_time"):
        value = task_data.get(field_name)
        if value is not None and not TIME_PATTERN.fullmatch(str(value)):
            raise HTTPException(
                status_code=status.HTTP_422_UNPROCESSABLE_CONTENT,
                detail=f"{field_name} must use HH:MM 24-hour format.",
            )
    if "due_date" in task_data:
        if parse_task_date(task_data["due_date"]) is None:
            raise HTTPException(status_code=422, detail="Invalid task due date.")
    if "estimated_minutes" in task_data:
        duration = task_data["estimated_minutes"]
        if type(duration) is not int or duration < 0:
            raise HTTPException(status_code=422, detail="Invalid task duration.")
    if "title" in task_data and not (task_data["title"] or "").strip():
        raise HTTPException(status_code=422, detail="A task title is required.")
    if "entity_id" in task_data:
        identifier = task_data["entity_id"]
        if not isinstance(identifier, str) or not identifier.strip():
            raise HTTPException(status_code=422, detail="Invalid task entity ID.")
    if "steps" in task_data:
        steps = task_data["steps"]
        if not isinstance(steps, list) or any(
            not isinstance(step, dict)
            or any(not isinstance(step.get(key), str) or not step[key].strip()
                   for key in ("id", "name"))
            or type(step.get("minutes", 15)) is not int
            or step.get("minutes", 15) < 1
            for step in steps
        ):
            raise HTTPException(status_code=422, detail="Invalid task steps.")


def parse_task_date(value: object) -> datetime | None:
    if not isinstance(value, str) or not DATE_PATTERN.fullmatch(value):
        return None
    try:
        return datetime.fromisoformat(value)
    except ValueError:
        return None


def minutes_between(start: str, end: str) -> int:
    start_hour, start_minute = map(int, start.split(":"))
    end_hour, end_minute = map(int, end.split(":"))
    return (60 * (end_hour - start_hour) + end_minute - start_minute) % 1440


def schedule_end(due: datetime, duration: int) -> str | None:
    if duration == 0:
        return None
    end = (due.hour * 60 + due.minute + duration) % 1440
    return f"{end // 60:02}:{end % 60:02}"


def normalize_schedule(
    changes: dict[str, Any], current: dict[str, Any] | None,
) -> dict[str, Any]:
    """Use due_date as the canonical timestamp and preserve its wall-clock offset."""
    current = current or {}
    raw = changes.get("due_date", current.get("due_date"))
    due = parse_task_date(raw)
    if due is None:
        # Older API records can have times without a verified calendar day.
        return changes

    old_due = parse_task_date(current.get("due_date"))
    start = changes.get("start_time")
    supplied_timestamp = "due_date" in changes and len(raw) > 10
    if supplied_timestamp and start is not None and start != due.strftime("%H:%M"):
        raise HTTPException(status_code=422, detail="Start time conflicts with task due date.")
    if not supplied_timestamp:
        if start is None and len(raw) == 10:
            previous = current.get("start_time")
            if isinstance(previous, str) and TIME_PATTERN.fullmatch(previous):
                start = previous
            elif old_due is not None:
                start = old_due.strftime("%H:%M")
        if start is not None:
            hour, minute = map(int, start.split(":"))
            due = due.replace(hour=hour, minute=minute, second=0, microsecond=0)
        if len(raw) == 10 and old_due is not None:
            due = due.replace(tzinfo=old_due.tzinfo)

    normalized = {**changes, "due_date": due.isoformat(), "start_time": due.strftime("%H:%M")}
    if "end_time" in changes:
        end = changes["end_time"]
        if "estimated_minutes" in changes:
            if end != schedule_end(due, changes["estimated_minutes"]):
                raise HTTPException(status_code=422, detail="End time conflicts with task duration.")
        elif end is not None:
            normalized["estimated_minutes"] = minutes_between(normalized["start_time"], end)
        elif "estimated_minutes" in current:
            normalized["estimated_minutes"] = 0
    else:
        old_start = old_due.strftime("%H:%M") if old_due else current.get("start_time")
        start_changed = old_start != normalized["start_time"]
        if start_changed or "estimated_minutes" in changes:
            duration = changes.get("estimated_minutes", current.get("estimated_minutes"))
            if duration is None:
                old_end = current.get("end_time")
                if (isinstance(old_start, str) and TIME_PATTERN.fullmatch(old_start)
                        and isinstance(old_end, str) and TIME_PATTERN.fullmatch(old_end)):
                    duration = minutes_between(old_start, old_end)
            if type(duration) is int and duration >= 0:
                normalized["end_time"] = schedule_end(due, duration)
    return normalized
