import argparse
import hashlib
import json
import shutil
from datetime import date, datetime, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ARTIFACTS = ROOT.parent / "artifacts"
CATEGORIES = ["Work", "Personal", "Study", "Health", "Finance", "Journal",
              "Engineering", "Career", "Fitness", "Home", "Community", "Creative"]
PRIORITIES = ["High", "Medium", "Low"]
MOODS = ["Good", "Neutral", "Happy", "Anxious", "Good", "Sad"]
COLORS = [0xFF1E88E5, 0xFF00897B, 0xFF7E57C2, 0xFFEF6C00, 0xFF43A047, 0xFFC2185B]
PROJECTS = [
    ("Engineering", "Ship the Python API pagination endpoint", "Confirm cursor semantics|Write pagination tests|Implement cursor encoding|Check the staging fixture|Prepare the handover"),
    ("Work", "Review pending GitHub pull requests", "Triage the queue|Read the changed code|Run focused tests|Write review comments|Record follow-up items"),
    ("Career", "Prepare for the technical interview", "List likely topics|Outline the system design|Solve a timed exercise|Practice aloud|Summarize gaps"),
    ("Engineering", "Validate Flutter feature testing", "Read acceptance criteria|Cover the Windows flows|Exercise Android navigation|Log reproducible issues|Share the test summary"),
    ("Study", "Study machine learning for 60 minutes", "Set a learning goal|Read the evaluation chapter|Build a toy classifier|Compare precision and recall|Write a revision note"),
    ("Fitness", "Prepare a four-week running plan", "Review mileage|Select easy sessions|Schedule intervals|Add recovery days|Save the route notes"),
    ("Personal", "Review weekly productivity", "Compare completed work|Review skipped routines|Identify distractions|Pick a change for next week|Write the Friday reflection"),
    ("Finance", "Plan monthly expenses", "List fixed bills|Compare variable spending|Set a savings target|Schedule bill reminders|Close the draft budget"),
    ("Health", "Prepare a balanced freezer meal plan", "Check pantry supplies|Choose three meals|Build a grocery list|Batch cook the portions|Label the containers"),
    ("Home", "Organize the home workstation", "Sort desk drawers|Route the cables|Check workshop tools|Recycle spare packaging|Photograph the setup"),
    ("Community", "Prepare a coding meetup workshop", "Choose the exercise|Create starter files|Test the walkthrough|Draft attendee notes|Pack adapter cables"),
    ("Creative", "Edit the neighborhood photo essay", "Select a theme|Shortlist photographs|Edit color balance|Draft captions|Export the contact sheet"),
    ("Engineering", "Replace the flaky export test", "Read the failure log|Reproduce with fake data|Remove clock coupling|Verify repeatability|Document the original failure"),
    ("Work", "Prepare the next sprint plan", "Review support requests|Estimate open stories|Identify dependencies|Sequence work|Draft the planning notes"),
    ("Career", "Update the Flutter portfolio case study", "Select screenshots|Describe the user problem|Outline tradeoffs|Add outcomes|Proofread the case study"),
    ("Study", "Practice SQL query optimization", "Create the toy schema|Load synthetic rows|Review the query plan|Compare two indexes|Record timings"),
    ("Health", "Improve the evening sleep routine", "Check the last seven nights|Pick a stable bedtime|Move caffeine earlier|Prepare a wind-down list|Set the reminder"),
    ("Finance", "Review software subscription renewals", "List renewal dates|Compare actual usage|Check free tiers|Set next-month budget|Confirm cancellations"),
    ("Home", "Prepare the balcony herb garden", "Check sun exposure|Pick herbs|Buy the planters|Label the seedlings|Set watering reminders"),
    ("Community", "Organize the library volunteer shift", "Confirm the shift times|Prepare welcome notes|Count supplies|Assign setup roles|Compile cleanup notes"),
    ("Creative", "Outline the engineering newsletter", "Gather release notes|Choose the main story|Draft a code example|Verify references|Queue the final draft"),
    ("Engineering", "Reduce startup time in the sample app", "Record a cold start|Isolate initialization costs|Move nonessential work|Repeat profiling|Save the comparison"),
    ("Work", "Write the monthly project update", "Check completed stories|Summarize open risks|Capture demo notes|Review with a peer|Publish the update"),
    ("Career", "Set up a mock interview session", "Choose questions|Book a review slot|Prepare an architecture sketch|Record feedback|Add two practice tasks"),
    ("Study", "Learn Flutter accessibility semantics", "Read examples|Add labels to the demo|Inspect keyboard order|Try screen-reader actions|Write observations"),
    ("Fitness", "Plan a strength training week", "Check equipment|Set rep targets|Choose an easy warm-up|Plan rest days|Review form notes"),
    ("Health", "Build a weekly meal rotation", "Check leftovers|Choose two lunches|Calculate ingredient quantities|Prepare a shopping list|Store the plan"),
    ("Personal", "Plan a weekend reading retreat", "Choose a short book|Block a quiet morning|Pack a notebook|Draft reflection prompts|Log the finished chapter"),
    ("Finance", "Create a travel sinking fund", "Estimate rail costs|Compare accommodation|Choose a monthly deposit|Check available balance|Schedule the review"),
    ("Journal", "Write the quarterly work reflection", "Review daily notes|Identify three wins|Compare setbacks|Write next-quarter intentions|Save the reflection"),
]
ROUTINES = [
    ("Fitness", "Complete morning mobility"), ("Study", "Read a technical paper"),
    ("Health", "Prepare a weekday lunch"), ("Work", "Review the sprint board"),
    ("Engineering", "Exercise the smoke suite"), ("Health", "Take a walking break"),
    ("Personal", "Plan tomorrow's focus block"), ("Finance", "Review household expenses"),
    ("Home", "Water the balcony herbs"), ("Fitness", "Run an easy neighborhood loop"),
    ("Study", "Practice Python exercises"), ("Creative", "Write a page of field notes"),
    ("Career", "Review interview flashcards"), ("Community", "Check in with the study group"),
    ("Personal", "Review screen time"),
]
QUICK = ["Check the API timeout dashboard", "Reorder pantry staples", "Review gradient descent notes",
         "Prepare a walking route", "Categorize grocery receipts", "Write a one-minute check-in",
         "Update the version matrix", "Draft a system design diagram", "Replace running shoelaces",
         "Sort the spare charger drawer", "Prepare a meetup question", "Print the contact sheet"]
GOALS = ["Secondhand standing desk", "Train ticket for the coast", "Used Python reference book",
         "Community workshop kit", "Running group registration", "Keyboard switches",
         "Museum day pass", "Trail running socks", "Personal finance workbook", "Portable tool roll",
         "Design conference ticket", "Art print set", "Desk lamp", "Practice interview session",
         "Indoor herb starter kit", "Library print credit", "Coffee tasting class",
         "Reusable meal containers", "Photo zine materials", "Resistance bands"]
RULES = ["Run targeted tests before review", "Check the edge case first", "Keep interview answers concise",
         "Verify focus order", "Record a learning takeaway", "Warm up before training",
         "Record blockers in the work log", "Reconcile the weekly budget", "Plan three simple meals",
         "Leave the workspace ready", "Keep guides accessible", "Back up original photos",
         "Write a minimal reproduction", "Record estimates alongside scope", "Use clear demo labels",
         "Check assumptions before analysis", "Put screens away before bed", "Review renewal terms",
         "Start meetings with a goal", "Take a short reset between focus blocks"]
REFLECTIONS = [
    "The API tests caught a page-boundary bug. I split implementation and review so the next handoff has a small, reproducible example.",
    "I kept the exercise session short and finished it. A consistent time block helped more than waiting for a free afternoon.",
    "The classifier looked good until I compared recall by group. Tomorrow I will rerun the exercise with a balanced sample.",
    "I started two tasks without finishing either. I will choose one deliverable early and leave messages until after lunch.",
    "I found recurring expenses I can trim without changing my savings plan. I will review the new budget after the next statement.",
    "The Flutter checklist was clearer after I wrote down the expected result for every step. I will keep that format for the Android pass.",
    "Quiet day. I read a chapter and took a walk.",
    "Explaining the failing test during pairing made it easier to see where our assumptions differed.",
    "Interruptions broke my focus block. I left a short note so I can resume quickly tomorrow.",
    "I set aside time to write a reflection, but the first sentence was the most useful. Next week I will keep the routine light.",
]
SCOPES = ["the weekly review", "the follow-up", "the next milestone", "the revised plan", "the upcoming session"]


def make_data(anchor):
    def day(offset):
        return (anchor + timedelta(days=offset)).isoformat()

    tasks, magic, steps, habits = [], [], [], []

    def add_task(name, category, offset, **overrides):
        i = len(tasks)
        done = offset < 0 and i % 7 not in (0, 4)
        status = "Completed" if done else "Not Started"
        if offset < 0 and not done and i % 8 == 0:
            status = "Cancelled"
        hour = [None, 8, 10, 13, 17, 23, 0][i % 7]
        description = "" if i % 9 == 0 else f"Focus on {SCOPES[i % 5]} and record the outcome."
        if i % 15 == 1:
            description = (f"Prepare a reproducible result for {name.lower()}. Write down the starting state, "
                           "the assumptions to check, and which evidence will be needed at the handoff.\n\n"
                           "Keep the change small. Explain the expected outcome and how to repeat the least obvious step. "
                           "Record unfinished work so it can be picked up at the next review.")
        if hour is not None and i % 5 == 1:
            description += f"\n⏰ Schedule Start: {hour:02d}:00\n⏰ Schedule End: {(hour+1)%24:02d}:00\n⏰ Schedule Bonus: 20 points"
        row = dict(id=f"qa-task-{i:03d}", task=name, dueDate=day(offset), category=category,
                   priority=PRIORITIES[i % 3], done=done, status=status, description=description,
                   delegatedTo="QA review partner" if i % 17 == 0 else None,
                   urgent=i % 6 == 0, important=i % 3 == 0, hourSlot=hour,
                   estimatedMinutes=[15, 30, 45, 60, 90][i % 5], colorValue=COLORS[i % 6],
                   repeatTask=False, repeatFrequency=None, recurringSeriesId=None, routineEnabled=True)
        row.update(overrides)
        tasks.append(row)
        return row

    for i, (category, name, actions) in enumerate(PROJECTS):
        offset = 0 if i < 3 else [-1, -6, -18, -37, -62, -90, 2, 8, 16, 30][(i-3) % 10]
        task = add_task(name, category, offset)
        ids = [f"{task['id']}-step-{j+1}" for j in range(5)]
        magic.append(dict(taskId=task["id"], estimate=dict(low=35, likely=65, high=110,
                          assumptions="Use existing local notes and one review pass.",
                          uncertainty="A failed check may need a second pass.", overridden=i % 4 == 0)))
        for j, action in enumerate(actions.split("|")):
            nested = i % 3 == 0 and j in (1, 2)
            done = task["done"] or (task["status"] == "Not Started" and i % 3 != 0 and j < i % 4)
            steps.append(dict(taskId=task["id"], id=ids[j], name=action, parent_id=ids[0] if nested else None,
                              description="" if j == 4 else f"Capture the result for {name.lower()}.",
                              status="Completed" if done else "Not Started", minutes=[5, 15, 20, 15, 10][j],
                              urgent=j == 3, important=j in (0, 1), actual_minutes=10+2*j if done else None,
                              completed_at=f"{day(min(0, offset))}T16:{j*7:02d}:00" if done else None))
    for i, (category, name) in enumerate(ROUTINES):
        offset = -80 + i*4
        repeat = ["Daily", "Weekly", "Monthly", "Yearly"][i % 4]
        flags = dict(repeatTask=True, repeatFrequency=repeat, recurringSeriesId=f"qa-series-{i:02d}",
                     routineEnabled=i % 5 != 4)
        task = add_task(name, category, offset, **flags)
        habits.append(dict(taskId=task["id"], name=name, **flags))
        if i < 10 and repeat in ("Daily", "Weekly"):
            add_task(name, category, offset + (1 if repeat == "Daily" else 7), **flags)
    for i in range(100-len(tasks)):
        offset = [-89, -69, -47, -24, -12, -3, -1, 0, 1, 5, 12, 21, 30][i % 13]
        suffix = "" if i < 12 else f" for {SCOPES[i//12-1]}"
        add_task(QUICK[i % 12] + suffix, CATEGORIES[i % 12], offset)

    journals = []
    for i in range(60):
        when = day(-(i*90//59))
        entries = [task for task in tasks if task["dueDate"] == when]
        done = sum(task["done"] for task in entries)
        reflection = REFLECTIONS[i % 10]
        if i >= 10:
            reflection += f" Next step: {QUICK[i % 12].lower()}."
        if i % 7 == 0:
            reflection += "\n\nThis week's experiment is to protect a time block after breakfast. I will note what interrupted it and adjust tomorrow."
        journals.append(dict(date=when, mood=MOODS[i % 6], reflection=reflection, completedTasks=done,
                             totalTasks=len(entries), productivityScore=int(100*done/len(entries)+0.5) if entries else 0))

    rewards = []
    for i, name in enumerate(GOALS):
        amount = [50, 120, 300, 800, 1500, 3500][i % 6]
        rewards.append(dict(id=f"qa-reward-{i:02d}", name=name, targetAmountRupees=amount,
                            savedAmountRupees=[amount, amount//3, 0, amount//2, 0][i % 5],
                            status=["Achieved", "In Progress", "In Progress", "Paused", "Cancelled"][i % 5],
                            createdAt=day(-85+i*3), completedAt=day(-30+i) if i % 5 == 0 else None,
                            deadline=day(10+i), category=CATEGORIES[i % 12], priority=PRIORITIES[i % 3],
                            description=f"Set aside funds for {name.lower()} after the weekly budget review."))

    rules = []
    for i, name in enumerate(RULES):
        linked = tasks[i] if i % 3 != 2 and i > 0 else None
        rules.append(dict(id=f"qa-rule-{i:02d}", name=name, description=f"Before closing the work block: {name.lower()}.",
                          linkedTask=linked["task"] if linked else "",
                          linkedPhase=steps[i*5]["name"] if linked and i % 4 == 0 else "",
                          createdAt=day(-80+i), repeatType="Daily" if i % 3 else "Weekly", enabled=i % 7 != 6,
                          archived=i == 19, streakTracking=i % 2 == 0,
                          options=[dict(id=f"qa-option-{i}-{j}", name=option, bonusPoints=10+j*5, pointsEarned=5+j)
                                   for j, option in enumerate(["Completed the short check", "Reviewed and recorded evidence"])],
                          history=[dict(date=day(-18+i//2), status="Followed" if i % 3 else "Missed")]))

    settings = dict(startScreen=0, theme="calm", palette="oceanTeal", fontFamily="minimal", fontScale="medium",
                    fontWeight="regular", layout="classic", cardAnimation="none", animationSpeed="normal",
                    chartStyle="flat", iconPack="outlined", systemTheme=False, autoDayNight=False, adaptiveColors=False,
                    mottos=dict(popupEnabled=False, frequencyMinutes=15, activeOnly=True), cloudSyncEnabled=False,
                    profile=dict(fullName="Momentum QA Persona", nickname="QA Persona", occupation="Software developer",
                                 bio="Synthetic local QA profile for weekly planning and delivery.", birthday="",
                                 favoriteTheme="Calm", avatarBorderStyle="", profilePhotoPath="", photoHistory=[]),
                    delegates=["QA review partner"])
    journey = [dict(id=f"qa-journey-{i:02d}", date=day(-5*i), type="Reflection",
                    title=f"Reflection on {tasks[i*2]['task'].lower()}", description=REFLECTIONS[i % 10],
                    relatedTaskName=tasks[i*2]["task"], colorValue=COLORS[i % 6]) for i in range(12)]
    mottos = [dict(id=f"qa-motto-{i:02d}", title=title, quote=quote, createdAt=day(-i),
                   favorite=i % 2 == 0, pinned=i == 0, todaysMotto=i == 0)
              for i, (title, quote) in enumerate([
                  ("Finish the loop", "Write down the result before starting the next thing."),
                  ("Make progress visible", "Make the smallest useful change and verify it."),
                  ("Protect focus", "Leave time for the work you planned."),
                  ("Recover deliberately", "A real break is part of a sustainable day."),
                  ("Keep learning", "Capture one question worth investigating tomorrow."),
                  ("Start simply", "Choose an action you can start in two minutes."),
              ])]
    return dict(tasks=tasks, magic_todo=magic, subtasks=steps, journals=journals, rewards=rewards,
                productivity=[dict(date=day(-i)) for i in range(90)], categories=CATEGORIES,
                habits=habits, instructions=rules, settings=settings, journey=journey, mottos=mottos)


def encoded(value):
    return (json.dumps(value, indent=2, ensure_ascii=False) + "\n").encode("utf-8")


def save_data(data, anchor, replace):
    folder = ARTIFACTS / "test_data"
    if folder.is_symlink() or folder.resolve() != folder:
        raise SystemExit("Refusing a linked fixture directory")
    folder.mkdir(parents=True, exist_ok=True)
    existing = list(folder.glob("*.json"))
    if existing and not replace:
        raise SystemExit("Fixtures already exist. Use --replace to regenerate with a backup.")
    if existing:
        backup_root = ARTIFACTS / "backups"
        if backup_root.resolve() != backup_root:
            raise SystemExit("Refusing a linked artifact backup directory")
        backup_root.mkdir(parents=True, exist_ok=True)
        backup = backup_root / ("fixtures-" + datetime.now().strftime("%Y%m%d-%H%M%S-%f"))
        backup.mkdir()
        for source in existing:
            shutil.copy2(source, backup / source.name)
    payload = {f"{key}.json": encoded(rows) for key, rows in data.items()}
    manifest = dict(schema=1, anchor=anchor.isoformat(), files={
        name: dict(sha256=hashlib.sha256(value).hexdigest(), count=len(data[name[:-5]]) if name != "settings.json" else 1)
        for name, value in payload.items()})
    payload["manifest.json"] = encoded(manifest)
    for name, value in payload.items():
        stage = folder / (name + ".new")
        with stage.open("xb") as output:
            output.write(value)
        stage.replace(folder / name)
    print(f"Wrote {len(payload)} fixture files for {anchor}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--date", type=date.fromisoformat, default=date.today())
    parser.add_argument("--replace", action="store_true", help="Regenerate after backing up the existing fixture JSON")
    args = parser.parse_args()
    save_data(make_data(args.date), args.date, args.replace)


if __name__ == "__main__":
    main()
