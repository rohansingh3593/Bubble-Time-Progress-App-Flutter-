# Repeatable device scenarios

Start with the QA app and a backup of whichever runtime you will exercise. Use the Tasks search and these seed titles. The original dataset was anchored to 15 December 2026. Regenerate fixtures and explicitly reset if you want Today to use a later date.

Search for these five specimens to check different task states and their category and delegate links. With the tracked fixture dates, their matching journal and Journey entries are in December 2026.

| Category | Search title | Expected result |
| --- | --- | --- |
| Travel | `Confirm the rail fare quote` | In progress and urgent with no time slot. `Plan the winter rail trip` has nested steps under `Compare rail routes`. |
| Family | `Send the reunion reminder` | Scheduled at midnight. `Prepare the family reunion` is completed with all five steps finished. |
| Volunteering | `Log the food bank donation` | Completed with a matching Journey reflection and a monthly routine in the same category. |
| Learning | `Cancel the duplicate course booking` | Cancelled with a matching Journey reflection and a yearly routine in the same category. |
| Maintenance | `Replace the workshop air filter` | Open and urgent at 11 p.m. `Inspect the tool cabinet` is disabled. |

| Test ID | Steps | Expected result |
|---|---|---|
| T01 | Open More → Tasks, search for `Ship the Python API pagination endpoint`. Use an impossible search string and clear it | One matching title, an empty result, then the task list returns |
| T02 | Add a task without a name. Supply a valid name, set High priority and a category, then save | Missing name is rejected. A valid task appears once with the chosen details |
| T03 | Edit the task from T02. Set a future due date and timed start/end, move it back to the current date, then clear the time in the planner | Same task identity. Correct day and time on each view. No duplicate in Tasks |
| T04 | Search for the Python API task. Open `0 of 4 subtasks`. Expand the first section and complete `Write pagination tests` | The parent and children render, one leaf completes, the task remains open, and the checklist reads 1 of 4 |
| T05 | Enter Focus on the same task, finish a leaf, select Save and exit, relaunch and resume. Finish remaining leaves and mark the parent complete. Reopen, rename, delete and undo | Resume targets the saved step. Completion is gated on the checklist. Undo restores the same task and progress |
| T06 | From Add Task or an existing task, open Magic Todo. Request Breakdown, edit a suggestion, add and nest a step, reorder sibling steps, and apply. Repeat but dismiss before saving | Draft suggestions have no persistence until applied and saved. Step hierarchy and order survive reopening |
| T07 | Open Magic language settings on an eligible offline build and try each tool. Test missing GGUF and an invalid file before importing a supported model | Missing and invalid inputs produce clear errors. A supported model can generate locally and never applies changes without review |
| J01 | Open Today → Journal or select a seeded historical date. Verify the mood and text, edit the reflection, navigate away, return, save, close, reopen, and undo deletion after deleting the entry | The existing text is intact. Draft and saved entry survive as intended. Only one saved reflection per day |
| R01 | Open reward goals and inspect Achieved, In Progress, Paused and Cancelled. Fund a goal, try zero and more than the balance, record spending, and open Reward Money History | Valid funding and spending are logged with the right balance. Invalid amounts leave values unchanged |
| P01 | Open Progress and choose Last 7, 30, and 90 Days. Open a date with completed tasks, then a zero-activity date. Compare the points and reason with Log & Earn | Counts and points reflect the selected window and recorded activity, and empty data is handled |
| H01 | Open Routines and streaks. Inspect `Complete morning mobility`, complete one occurrence, disable the series from the routine flow, then re-enable | Occurrences remain distinct. Streak changes reconcile. Disabled routine does not reappear as an active duplicate |
| I01 | Open Instructions and inspect an instruction linked to a task and phase. Submit an option, edit and disable a rule, then verify bonus/activity in Progress | Links resolve. A same-period update replaces history, and disabled rules no longer award points |
| M01 | Open Motivation, pin a motto, choose Today's motto and return to Today. Exercise reminder settings and restore them | Selected motto is shown and preferences survive reopening |
| Y01 | Open Journey and browse seeded manual reflections and daily summaries. Add and remove a manual milestone | The timeline groups matching days and only the selected item is removed |
| S01 | Open More → Settings. Change the start screen and palette, navigate to detail screens, then restart. Repeat with desktop resize and Android narrow layout | Start preference persists. Existing palette background remains visible and fixed on supported screens |
| V01 | In a disposable QA session with microphone permission, trigger voice task review and speak a fictional task. Test cancel, then review and confirm | No task before review or after cancel. Confirm saves one interpretable task |
| D01 | Use the provided backup, reset and restore commands for one platform. Compare the other runtime and original Git snapshots before and after | Only the selected runtime changes. A previous-state backup exists and corrupt checksums are rejected |
| E01 | Repeat the same navigation and input on both native platforms and inspect app logs and screenshots | Equivalent screen behavior at supported sizes. Report differences with the route, display size, and captured evidence |
