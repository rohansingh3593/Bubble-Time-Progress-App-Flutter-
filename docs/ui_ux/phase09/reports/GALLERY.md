# Before-and-after gallery

Chrome images use the local release in Chrome 159 at 390 × 844 with Forest Glow. The core views use the default dark appearance. The profile pair shows the app's light appearance after entering the same synthetic username. The Chrome runner enables Flutter's accessible DOM, starts a fresh browser context with a synthetic `Review the project notes` task and loads assets over loopback. The empty startup view precedes creation of that task. Each pair uses the same platform, viewport, fixture and theme.

The gallery shares one image per comparison when both captures are byte-for-byte identical. The After column marks those comparisons as **Identical**.

| Release Chrome view | Before | After | What to inspect |
| --- | --- | --- | --- |
| Today, empty | [Before](../before/chrome-today-empty.jpg) | [After](../after/chrome-today-empty.jpg) | Supported keyboard command in the app bar. |
| Today, populated | [Before](../before/chrome-today-populated.jpg) | [After](../after/chrome-today-populated.jpg) | Readable count beneath the task list and task metadata. |
| Plan, Day | [Before](../before/chrome-plan-day.jpg) | [After](../after/chrome-plan-day.jpg) | Shared task entry and agenda status. |
| Plan, Week | [Before](../before/chrome-plan-week.jpg) | [After](../after/chrome-plan-week.jpg) | Time progression and current-day outline. |
| Plan, Month | [Before](../before/chrome-plan-month.jpg) | [After](../after/chrome-plan-month.jpg) | Elapsed versus remaining bubbles and agenda count. |
| Plan, Year | [Before](../before/chrome-plan-year.jpg) | [Identical](../before/chrome-plan-year.jpg) | Year overview at the initial scroll position. |
| Tasks | [Before](../before/chrome-tasks.jpg) | [After](../after/chrome-tasks.jpg) | Metadata and app bar command. |
| Add Task | [Before](../before/chrome-task-form.jpg) | [After](../after/chrome-task-form.jpg) | Typed command appears next to Magic Todo. |
| Magic Todo | [Before](../before/chrome-magic-todo.jpg) | [After](../after/chrome-magic-todo.jpg) | Native requirements and suggestion states. |
| Journal | [Before](../before/chrome-journal.jpg) | [After](../after/chrome-journal.jpg) | Date selector and writing layout. |
| Journey | [Before](../before/chrome-journey.jpg) | [After](../after/chrome-journey.jpg) | Labeled productivity and timeline hierarchy. |
| Progress | [Before](../before/chrome-progress.jpg) | [After](../after/chrome-progress.jpg) | Chart values guide users to daily detail. |
| Streak | [Before](../before/chrome-streak.jpg) | [Identical](../before/chrome-streak.jpg) | Streak board at the initial scroll position. |
| Profile and milestones | [Before](../before/chrome-profile.jpg) | [Identical](../before/chrome-profile.jpg) | Profile name, rank, milestones and Journey entry. |
| Instructions | [Before](../before/chrome-instructions.jpg) | [Identical](../before/chrome-instructions.jpg) | Initial metrics and empty instruction list. |
| Goals | [Before](../before/chrome-goals.jpg) | [Identical](../before/chrome-goals.jpg) | First-run state throughout the goal route. The populated widget fixture below shows the changed card actions. |
| More | [Before](../before/chrome-more.jpg) | [After](../after/chrome-more.jpg) | Filled search field. |
| More, no result | [Before](../before/chrome-more-empty-search.jpg) | [After](../after/chrome-more-empty-search.jpg) | Visible recovery action. |
| Settings | [Before](../before/chrome-settings.jpg) | [After](../after/chrome-settings.jpg) | High-contrast groups for Appearance and Startup and reminders. |
| Typed command | [Before](../before/chrome-typed-command.jpg) | [After](../after/chrome-typed-command.jpg) | Command and review language. |
| Motivation | [Before](../before/chrome-motivation.jpg) | [Identical](../before/chrome-motivation.jpg) | Quote entry points. |
| Log & Earn | [Before](../before/chrome-log-earn.jpg) | [Identical](../before/chrome-log-earn.jpg) | Filters and completion controls. |
| Reward budget | [Before](../before/chrome-reward-budget.jpg) | [Identical](../before/chrome-reward-budget.jpg) | Personal tracking and recent activity. |

The Flutter captures below use a 390 × 844 logical viewport at 2× raster resolution and the same seeded Hive fixture within each pair. They support close comparison of populated and alternate-theme states. The renderer uses Arial on this host because the harness could not resolve Inter. Application release images above use the app's resolved font behavior.

| Flutter capture | Before | After | What to inspect |
| --- | --- | --- | --- |
| Day detail, light | [Before](../before/widget-light-day-detail.jpg) | [After](../after/widget-light-day-detail.jpg) | Shared task commands and rich task metadata. |
| More, light | [Before](../before/widget-light-more.jpg) | [After](../after/widget-light-more.jpg) | Legible search field over the original wallpaper. |
| Settings, light | [Before](../before/widget-light-settings.jpg) | [After](../after/widget-light-settings.jpg) | Stronger surface contrast over the original wallpaper. |
| Settings, dark | [Before](../before/widget-dark-settings.jpg) | [After](../after/widget-dark-settings.jpg) | The same grouping in dark appearance. |
| Goal, light and populated | [Before](../before/widget-light-goals.jpg) | [After](../after/widget-light-goals.jpg) | Goal status and funding actions. |
| Journey, light and populated | [Before](../before/widget-light-journey.jpg) | [After](../after/widget-light-journey.jpg) | Milestone score and mood presentation. |
| Instruction, dark and populated | [Before](../before/widget-dark-instructions.jpg) | [Identical](../before/widget-dark-instructions.jpg) | Dark instruction list at the initial scroll position. [Measured contrast](../accessibility/CHECKS.md) |
| Streak, dark | [Before](../before/widget-dark-streak.jpg) | [Identical](../before/widget-dark-streak.jpg) | Dark streak board at the initial scroll position. |
| Magic Todo Break Down, light | [Before](../before/widget-light-magic-breakdown.jpg) | [After](../after/widget-light-magic-breakdown.jpg) | Rule-based starting points and a clear area for reviewing suggestions. |
| Focus, light and ready | [Before](../before/widget-focus.png) | [After](../after/widget-focus.png) | Explicit ready status beside the existing time estimate. |

The Android images use the same offline profile package and disposable Android 17 emulator (API 37) at 1080 × 2400 physical pixels and 420 dpi. The example has no user-created tasks. The wallpaper, native microphone action and navigation were checked in the installed app.

| Android profile view | Before | After |
| --- | --- | --- |
| Today | [Before](../before/android-today.jpg) | [After](../after/android-today.jpg) |
| Plan | [Before](../before/android-plan.jpg) | [After](../after/android-plan.jpg) |
| Progress | [Before](../before/android-progress.jpg) | [After](../after/android-progress.jpg) |
| More | [Before](../before/android-more.jpg) | [After](../after/android-more.jpg) |

## Reproduction

Install the locked `tool/ci/web` dependencies with `npm ci --prefix tool/ci/web`. Build web from the pinned checkout or candidate with `flutter build web --release --no-web-resources-cdn --no-wasm-dry-run --dart-define=MOMENTUM_CLOUD_SYNC_ENABLED=false`. Run the loopback capture commands against that build. The runner stores the browser version, fixture description, viewport, accessibility outline, state checks and any errors in a local manifest.

```powershell
$env:MOMENTUM_BUILD_COMMIT = (git rev-parse HEAD).Trim()
$env:MOMENTUM_AUDIT_JOURNEYS = '1'
node tool/ci/web/ui_audit.mjs build/web .dart_tool/phase09/chrome-capture
./script/capture_screenshots.ps1 -Theme both -Palette forestGlow `
  -FontDirectory C:/Windows/Fonts -OutputDirectory .dart_tool/phase09/widget-capture
```

Set `MOMENTUM_SOURCE_STATE=working-tree` for a local uncommitted candidate and `MOMENTUM_AUDIT_EXPECT_TYPED=1` to verify its capability-aware command on Today and Add Task. The [responsive matrix](../responsive/MATRIX.md) records separate release viewport captures. The [validation record](VALIDATION.md) describes Android, Windows and the state coverage limits.
