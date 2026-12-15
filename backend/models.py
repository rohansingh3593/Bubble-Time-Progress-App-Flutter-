from typing import Any, Literal

from pydantic import BaseModel, Field, StrictBool, StrictInt, StrictStr


class TaskUpdatePayload(BaseModel):
    title: str | None = None
    start_time: str | None = None
    end_time: str | None = None
    status: StrictStr = "Not Started"
    done: StrictBool = False
    updated_at: str | None = None
    category: StrictStr = "Personal"
    description: StrictStr = ""
    priority: StrictStr = "Medium"
    delegated_to: StrictStr | None = None
    repeat_frequency: StrictStr | None = None
    recurring_series_id: StrictStr | None = None
    hour_slot: StrictInt | None = None
    color_value: StrictInt = 0xFF1E88E5
    repeat_task: StrictBool = False
    urgent: StrictBool = False
    important: StrictBool = False
    routine_enabled: StrictBool = True

    model_config = {"extra": "allow"}


class TaskPayload(TaskUpdatePayload):
    task_id: str = Field(..., min_length=1)


class WebSocketEvent(BaseModel):
    event: Literal["ping", "subscribe"]
    data: dict[str, Any] = Field(default_factory=dict)


class BroadcastEvent(BaseModel):
    event: Literal[
        "task_created",
        "task_updated",
        "task_completed",
        "task_deleted",
        "schedule_changed",
    ]
    user_id: str
    data: dict[str, Any]
