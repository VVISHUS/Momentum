# Momentum V2

A personal macOS task tracker that turns meeting notes into tasks. Paste minutes (MOM), a Whisperflow summary or a transcript, or attach photos and screenshots. A Gemini agent creates, updates and assigns tasks, splits ownership between people and records who is blocked on whom. You review every proposed change before anything is saved.

## What's new compared with V1

| Feature | Details |
|---|---|
| Image input | Attach whiteboard photos, screenshots of notes, chats, slides or boards. Add them with Import Files, Paste Image (⇧⌘V) or drag and drop. Images are sent to Gemini with the text and saved with the meeting. You can submit images with no text at all. |
| Multiple owners | A task can have several owners. Each owner has an optional % share and a responsibility (their part of the work). The agent fills these in when the notes state them. You can edit them in the task inspector, which also has a "Split evenly" button. |
| Email tasks to a person | Drafts an email with a person's tasks, including their share and part, blockers and details. It opens in your default mail app, where you review it and press Send yourself. Nothing is ever sent automatically. The agent has no email tool. |
| Saved email addresses | The address is saved to the person the first time you email them, and filled in next time. You can also edit it in People. |
| Plan My Day | A one-page timeline of your day (default 10:00–18:00, lunch 14:00–15:00), built automatically from your open tasks, with a check-in block for others' tasks. It rebuilds instantly when you add a meeting, move lunch, finish a task or click Re-plan. Unfinished tasks move to the top of the next morning. See [Plan My Day](#plan-my-day). |
| Why this much time? | Each Gemini time estimate is saved with Gemini's one-line reason, any reasoning it returned, the model, the date and where it came from (meeting notes or the ✨ button). It's shown under **Time** in the task. If you change the minutes, the original suggestion is kept and marked "you changed it". |
| Gemini usage | Settings (⌘,) shows how many Gemini calls each feature made today and in total, with token counts. Meetings show the model, number of calls and Gemini's reasoning for that run. |
| Suggested time | Each task can have a suggested working time. Gemini sets it for new tasks from meeting notes. You can also type it, pick a preset (🕒), or click ✨ to ask Gemini for one task. |
| Focus timer | Built into the app: **Start 45m Timer** in a task's Time section counts down from the suggested time. You can pause, add 5 minutes or stop. A banner in the sidebar shows the countdown. When time is up you get a notification and sound, with options to mark the task done or add 15 minutes. Focused time is added to the task ("Time spent") and its history. The timer keeps running if you quit and reopen the app. Starting it moves a To-do task to In progress. |
| Recently Deleted | Deleting a task (button, ⌫ or right-click) asks twice before it moves to **Recently Deleted**. There each task shows when it was deleted, and you can restore it (its dependencies come back) or delete it permanently, which also asks twice. **Empty** clears the whole list. |
| Separate data file | V2 uses `tracker-v2.json`. On first launch it imports V1's `tracker.json`. V1's file is never modified. |

## Windows version

A Windows build lives in [windows/](windows/). It is an Electron app with the same features and the same data file format, so `tracker-v2.json` can be moved between a Mac and a PC (Settings → Data → Export / Import). See [windows/README.md](windows/README.md) for install and build steps.

## Build and run

```bash
cp .env.example .env  # optional: local settings, gitignored
./build.sh --install  # builds, quits a running Momentum, installs to /Applications
open -a Momentum
```

`--install` removes the build copy in `dist/` afterwards, so only one Momentum appears in Launchpad/Apps and Spotlight. Plain `./build.sh` leaves the app in `dist/` for testing. Run `--install` afterwards to replace the installed copy.

Requirements:

- macOS 14 or later.
- Swift toolchain. Command Line Tools are enough; Xcode is not needed.
- `build.sh` compiles against the macOS 26.5 SDK.

## Setup

1. Open **Settings** (⚙︎ Settings at the bottom of the sidebar, or ⌘,) and paste your Gemini API key. It is stored in the macOS Keychain. If you already used V1, the key carries over. Alternatively, put it in `.env` as `GEMINI_API_KEY` and run `./build.sh --set-key`. Never commit `.env`; `.gitignore` excludes it.
2. Choose a model. `gemini-3.5-flash-lite` has been tested end to end, including with image input.
3. Under **You**, check your name and add aliases.

Each new build asks once for Keychain access. Click **Always Allow**.

## Using it

The bottom of the sidebar always shows **Process Meeting Notes** (the main action), with a **⚙︎ Settings** row below it.

### Processing notes

1. Click **Process Meeting Notes** at the bottom of the sidebar (or File → Process Meeting Notes…, ⇧⌘N).
2. Add your input:
   - Paste text, or click **Import Files…** for `.txt`, `.md`, `.vtt` or `.srt` files and images.
   - Click **Paste Image** (⇧⌘V) to add an image from the clipboard.
   - Or drop images onto the dashed area.
3. Click **Run Agent**. Its trace shows each step.
4. Review the proposals. New tasks show owners as "Rahul 70% (frontend), Vaibhav 30% (metrics API)". Untick anything wrong, then click **Apply**.

### Owners

In the task inspector, the Owners section has:

- A person picker for each owner.
- A % share field.
- A responsibility field.
- ✉︎ to email that owner this task.
- ⊖ to remove the owner.

Below the list are **Add owner…** and **Split evenly**. A warning appears when the shares don't add up to 100%.

A task counts as **yours** when you are any of its owners. Others' Tasks groups tasks by their first owner who isn't you.

### Emailing tasks

| Where | What it sends |
|---|---|
| People → ✉︎ next to a person | All of that person's open tasks |
| Others' Tasks → "Email tasks…" in a person's section header | That person's open tasks |
| Task inspector → ✉︎ next to an owner | Just that task |

In the composer:

1. Choose which tasks to include and add an optional personal note.
2. Choose whether to include details and responsibilities, and blockers.
3. Check the preview.
4. Click **Open in Mail App** to open a pre-filled draft in your default mail client, or **Copy Text** to paste it elsewhere, such as Gmail on the web or Slack.

When you open the draft, the address is saved and each included task gets an "Emailed to …" history note.

### Plan My Day

This is the first item in the sidebar and opens when the app starts. Today's plan is created automatically the first time you open the app each day, and again at midnight if the app is running.

**How tasks are placed:** your open tasks are packed into the free time between lunch and meetings, in this order:

1. Tasks you moved yourself (⋯ → Move Earlier/Later)
2. **Carried over:** planned on an earlier day but not finished
3. Tasks someone else is waiting on
4. Overdue, then due today
5. In progress
6. Priority, then due date

Each task gets its suggested time, minus any time already worked (from the timer or a block that was running when you re-planned). Tasks with no suggested time get 30 minutes. **Estimate with Gemini** fills them in. A long task is split around meetings and lunch ("Part 1 of 2"). Tasks blocked by someone else aren't scheduled; they're listed under **Blocked** and go into the check-in instead.

**Check on others' tasks:** one 10–30 minute block, right after lunch if possible. For each person it lists the tasks you're waiting on them for, plus their tasks that are overdue or due by tomorrow. Each person has an ✉︎ button that drafts an email.

**Changing the plan:**

| You do | The plan |
|---|---|
| Add Meeting (title, start, end or a quick length) | Rebuilds the rest of the day around it. Edit or remove meetings from their card. |
| Hours & Lunch | Change today's working hours or lunch, or choose No Lunch Today. **Use as Default** keeps the change for future days. |
| Tick a task done | Frees its remaining time and pulls the rest of the day earlier |
| ⋯ → Not Today | Removes the task from today's plan. You can add it back from **Not today**. |
| Re-plan from Now (⌘R) | Keeps everything before now as it was and rebuilds the rest with your open tasks. Use it after missed slots or new tasks; banners suggest it when needed. |
| ▶ on a task | Starts the timer for that block's length |

**Missed and unfinished tasks:** a past block whose task is still open is marked **Missed**. Re-plan to fit it in later today. Anything still open at midnight, plus anything under **Doesn't fit today**, is planned first thing the next morning and tagged **Carried over**.

**Reminders** (🔔 in the toolbar, on by default): a notification when each task block starts, when the check-in starts, at lunch, and 5 minutes before each meeting. They're rescheduled every time the plan changes.

### Timer

Why not Apple's Clock app? macOS has no public API that lets another app start a Clock timer for a set time, so Momentum has its own timer.

1. Select a task. In **Time**, set the suggested time: type minutes, pick a preset, or click ✨ for Gemini's estimate.
2. Click **Start … Timer**. It counts down from exactly that time.
3. Use **Pause/Resume**, **+5 min**, **Stop** (logs time so far) or **Done** (stops, logs and marks the task done).
4. Only one timer runs at a time. Starting a timer on another task stops the current one and logs its time.

The first time you start a timer, macOS asks whether Momentum may send notifications. Allow it to get the "Time's up" alert when the app is in the background.

### Search, filter and sort

Every task list (Focus, My Tasks, Waiting on…, Others' Tasks, All Open, Done & Cancelled) has:

- **Search** (top right): matches the task name, key (T-12), details and owner names. Several words must all match, e.g. `rahul gpu`.
- **Priority:** pick one or more of Urgent, High, Medium, Low.
- **Created:** today, last 7 days, last 30 days, or older than 30 days.
- **Time:** suggested time up to 30 min, 30 min–2 h, over 2 h, or none.
- **Sort:** default page order, priority, due date, newest or oldest created, shortest or longest suggested time, or name A–Z. Your sort choice is remembered; filters reset when you switch pages.

While filters are on, the bar shows "N of M" and a **Clear** button.

### Views

| View | Shows |
|---|---|
| Plan My Day | Today's timeline: tasks, meetings, lunch, check-ins, free time, missed and carried-over tasks |
| Focus | Who is waiting on you → overdue and due this week → in progress → waiting on others → up next |
| My Tasks | Tasks where you are any of the owners |
| Waiting on You | Your open tasks that someone else's task is blocked by |
| You're Waiting On | Your open tasks blocked by a task you don't own |
| Others' Tasks | Teammates' open tasks grouped by person, with email buttons |
| Recently Deleted | Deleted tasks with their deletion date. Restore or delete permanently. |
| Meetings | Processed notes, attached images (click to open), the agent's summary and the tasks each meeting touched |
| People | Names, aliases, email addresses and open-task counts |

## Gemini quota

**Settings → Gemini quota today** shows:

- tokens used today (in and out) and requests today
- how many times you hit the rate limit (429)
- requests and tokens in the last minute
- when the free daily quota resets (midnight Pacific time, shown in your local time)

Google's API doesn't tell apps how much quota is left. So Momentum counts its own calls, and you enter your model's free limits (requests per day, and optionally tokens per minute) from [Google's rate-limits page](https://ai.google.dev/gemini-api/docs/rate-limits). The limits are saved per model. With a limit set, it shows "N of M requests left today" with a bar. Use of the same key outside this app isn't counted.

## Where Gemini is used

Gemini is called only when you ask for it. Nothing runs in the background, and planning, the timer and email never call it.

| Where | When | Calls | What it returns | What's saved |
|---|---|---|---|---|
| Process Meeting Notes | You click **Run Agent** | One per agent step: about 3–8 for typical notes, at most 30. Each step sends the whole conversation so far. | Function calls (search, create or update tasks, dependencies, `estimate_minutes` + `estimate_reason`, `finish` with a summary) and, on some models, thought summaries | The meeting (text, images, summary, model, number of calls, reasoning); the changes you accept; each task's `estimateInfo` |
| ✨ in a task's Time section | You click it | 1 | JSON `{"minutes", "reason"}` and, on some models, thought summaries | The task's minutes and `estimateInfo` |
| Plan My Day → **Estimate with Gemini** | You click it | 1 per task without a time | Same as ✨ | Same as ✨ |
| Settings → **Test & Load Models**, or the first run with no model chosen | You click it, or once to pick a model | 1–2 (a list, not a generation) | Model names | The chosen model name |

The model is whatever is set in Settings (currently `gemini-3.5-flash-lite`). Flash-Lite usually returns no reasoning text, so only the one-line reason is saved. `gemini-3.5-flash` returns full reasoning, which is saved and shown under **Gemini's reasoning**.

Retries after errors such as 429 or 503 count as separate calls in the usage log. Your API key is sent only to `generativelanguage.googleapis.com`.

## Data

Data is stored in `~/Library/Application Support/Momentum/`:

| Path | Contents |
|---|---|
| `tracker-v2.json` | All V2 data |
| `attachments/<meeting-id>/` | Images saved with each meeting, as downscaled JPEGs |
| `gemini-usage.json` | Log of Gemini calls: time, feature, model, status, tokens. Last 2,000 calls; no prompts or replies. |
| `tracker.json` | V1 data. Only read once, on V2's first launch. |

See [ARCHITECTURE.md](ARCHITECTURE.md) for internals.
