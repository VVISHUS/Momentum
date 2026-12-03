# Momentum V2 Architecture

V2 builds on V1. See `../V1/ARCHITECTURE.md`. This document covers the whole system and marks what changed in V2 with **[V2]**.

## Overview

```
┌──────────────────────────── Momentum.app (SwiftUI, macOS 14+) ────────────────────────────┐
│                                                                                            │
│  ContentView ── sidebar ──► TaskBoardView ──► TaskRow / TaskDetailView (inspector)         │
│      │                     MeetingsView · PeopleView · SettingsView                        │
│      │                            │                         │                              │
│      │ ⇧⌘N                        └──── ✉︎ ──► EmailComposerView [V2] ──► mailto: / copy   │
│      ▼                                                         │ (user sends manually)     │
│  IngestView  text + images [V2] (import · paste · drop)        ▼                           │
│      │ start()                         ▲ staged changes      Store.recordEmailShare [V2]   │
│      ▼                                 │                                                   │
│  MeetingAgent ── tool calls ──► tool handlers ── read-only ──► Store                       │
│      │  ▲                                                        ▲                         │
│      ▼  │ functionCall / functionResponse                        │ apply(accepted, images) │
│  GeminiClient ── HTTPS ──► generativelanguage.googleapis.com     │                         │
│                 (text + inlineData JPEG parts) [V2]              ▼                         │
│  Keychain (API key)      ~/Library/Application Support/Momentum/                           │
│                              tracker-v2.json [V2]  ·  attachments/<meeting-id>/*.jpg [V2]  │
└────────────────────────────────────────────────────────────────────────────────────────────┘
```

The design has the same three layers as V1:

1. **Store.** The single source of truth.
2. **Agent.** Read-only; its write tools only stage changes.
3. **UI.** Shows the Store, runs the agent, and applies only the changes you accept.

Email is a UI-only feature. The agent has no access to it.

## Files

| File | Responsibility |
|---|---|
| `Models.swift` | Value types. **[V2]** `Ownership` (personId, share %, responsibility); `TrackedTask.owners`; `Person.email`; `Meeting.attachments`; `ImageAttachment`. Every type has a tolerant `init(from:)` so V1 files decode, with `ownerId` becoming `owners`. |
| `Store.swift` | Persistence and lookups. **[V2]** Uses `tracker-v2.json` and imports V1 data once. Ownership-aware views. Saving and deleting attachments. `recordEmailShare`. `apply(...)` with an `images:` parameter. |
| `Gemini.swift` | Keychain and the REST client. **[V2]** Errors for 404, 429 and 503 tell you to switch model. Every request carries a `GeminiUsage.Feature` label and is recorded in `gemini-usage.json`. `thoughts(in:)` extracts thought-summary parts. |
| `Agent.swift` | The agent loop and tools. **[V2]** Images in the first user turn, an `owners[]` tool schema, ownership validation and updated prompt rules. |
| `IngestView.swift` | **[V2]** `ImageLoader` (downscale and JPEG encode), image strip, Import Files (multiple text and image files), Paste Image, drop zone. |
| `EmailComposerView` (in `EmailView.swift`) | **[V2]** Pick tasks, preview, then open a mailto draft or copy the text. |
| `TaskViews.swift` | **[V2]** Owners editor (picker, %, responsibility, email, remove, add, split evenly); rows show "Rahul 70%, You 30%"; email buttons on section headers. |
| `ContentView.swift` | **[V2]** Others' Tasks grouped by first owner who isn't you, with section IDs set to person IDs for email. |
| `OtherViews.swift` | **[V2]** Meeting image gallery, email field in People, Email tasks… action. |
| `FocusTimer.swift` | Countdown timer (`FocusTimer`, persisted in UserDefaults `focusTimerSession`), `TimeEstimator` (one-shot Gemini JSON call for a single task's estimate), `DeletePrompt` + `.doubleConfirm` (confirmation dialog followed by an "Are you sure?" alert), `TimerBanner` and `TimerControls`. |
| `Planner.swift` | `PlanDefaults` (hours, lunch and reminders in UserDefaults), the scheduler as a `Store` extension (`ensureTodayPlan`, `updatePlan`, `replan`, `schedule`, `planCandidates`, `followUps`, `carriedOverIds`, `movePlanTask`), and `PlanNotifier` (UNCalendarNotificationTrigger per block, replaced on every change). |
| `PlanView.swift` | The Plan My Day page: summary, banners, timeline cards, Doesn't fit / Not today / Blocked lists, `MeetingEditor` and `HoursEditor`. |
| `ContentView.swift` (sidebar bottom) | Timer banner, then the prominent **Process Meeting Notes** button, then a **Settings** row (`SettingsLink`). The File menu command "Process Meeting Notes…" (⇧⌘N, in `App.swift`) posts `.openProcessNotes`, which opens the same sheet. |
| `GeminiQuotaSection` (OtherViews.swift) | Today's usage from `GeminiUsage`, counted from midnight `America/Los_Angeles`, when free-tier daily quotas reset. Requests per model; tokens in, out and thought; 429 count; last-minute requests and tokens. User-entered limits are stored per model in UserDefaults (`quotaRPD.<model>`, `quotaTPM.<model>`), because the API exposes no remaining-quota endpoint. |
| `TaskViews.swift` (filter bar) | `TaskBoardView` filters and sorts its sections in memory: `.searchable` text (title, key, details, owner names; all words must match), `Set<Priority>`, `CreatedFilter`, `DurationFilter`. `TaskSort` is kept in `@AppStorage("taskSort")`; `.standard` keeps the page's own order (e.g. Focus groups). Filters live in `@State` and reset per page. |
| `App.swift` | Creates `Store` and `FocusTimer` together and injects both as environment objects. |
| `build.sh`, `scripts/` | `build.sh` loads `.env`; `--set-key` copies `GEMINI_API_KEY` into the Keychain. |

## Data model

```
StoreData                                   (tracker-v2.json)
├── people:   [Person]       id, name, aliases[], isMe, email [V2]
├── tasks:    [TrackedTask]  id, number → "T-12", title, details,
│                            owners: [Ownership] [V2]   ← replaces ownerId
│                                └ personId, share: Int? (0–100), responsibility
│                            status, priority, dueDate?, blockedBy: [task id],
│                            meetingIds[], notes[], timestamps,
│                            estimateMinutes?, timeSpent (s), deletedAt?,
│                            estimateInfo?: {minutes, reason, thoughts, source, model, date, meetingTitle?}
├── deletedTasks: [TrackedTask]   Recently Deleted (restorable)
├── plans: [DayPlan]         id "yyyy-MM-dd", dayStart/dayEnd, lunchStart/lunchEnd (minutes after midnight),
│                            meetings: [PlanMeeting], blocks: [PlanBlock], overflow, manualOrder,
│                            skipped, credited (minutes worked per task), plannedAt. 14 days kept.
├── meetings: [Meeting]      id, title, date, text, summary, changeCount,
│                            attachments: [file name] [V2], model, geminiCalls, reasoning
└── nextNumber
```

### Deletion

Deleted tasks move from `tasks` to `deletedTasks` and get a `deletedAt` time. Because every lookup and view reads only `tasks`, a deleted task disappears everywhere, including from blocker lists and agent search, without any filtering code. Other tasks keep their `blockedBy` links to it, so restoring brings the dependencies back. `purgeTasks` removes the task for good and clears those links. Both deleting and purging go through `.doubleConfirm`.

### Timer

`FocusTimer.Session` = {taskId, total, endDate?, pausedRemaining?}. While running, the time left is `endDate − now`. While paused, it is `pausedRemaining`. The view refreshes every 0.5 s. Each change to the session is saved to UserDefaults, so the countdown continues after a relaunch. If it ran out while the app was closed, it completes on the next launch. At zero: `store.logTime` adds the time to `timeSpent` and writes a history note, then a user notification, the "Glass" sound and a dock bounce follow, and the "Time's up" alert appears. Stop logs the time elapsed so far. If the task is deleted while its timer runs, the timer is cancelled without logging.

### Day planning

The scheduler is deterministic and runs locally; Gemini is used only for missing estimates. That keeps re-planning instant and predictable. `schedule(plan, now)`:

1. `startMin` = now rounded up to 5 minutes, limited to the working hours. For a future day it's the day start, and a past day is frozen.
2. **History:** task and check-in blocks that started before `startMin` are kept and cut at `startMin`. The cut part of a block running right now is added to `credited[task]`.
3. **Fixed:** lunch and meetings.
4. **Check-in:** if anyone needs checking on and there was no check-in earlier today, a block of 5 + 5 × people minutes (at most 30) goes into the first free time after lunch. If nothing fits there, it takes the last gap that fits.
5. **Tasks:** `planCandidates` (my open tasks, not skipped, not blocked by someone else), sorted by the key [manual order, carried over, someone waiting on me, overdue, due today, in progress, −priority, days to due, number]. Each task needs `max(min(est, 15), est − max(timer minutes, credited))` minutes, rounded up to 5. These are packed in order into the free gaps. Pieces shorter than 15 minutes aren't created. Whatever is left goes to `overflow`.
6. Back-to-back pieces of the same task are joined, split tasks are numbered "part i of n", and gaps of 10 minutes or more become `free` blocks.

**Carry-over:** `carriedOverIds(before:)` looks at the most recent earlier plan. Its task blocks whose task is still open come first in the new day and are tagged. `ensureTodayPlan` runs on appear, on `NSCalendarDayChanged` (midnight) and when the app becomes active (e.g. after the Mac wakes). It only creates a plan if today's doesn't exist, so a plan you've adjusted is never rebuilt behind your back.

**Automatic re-plans:** adding, editing or removing a meeting; changing hours or lunch; ticking a task done in the plan; Not Today / Add Back; Move Earlier/Later; Gemini estimates. Re-plan from Now covers missed slots and tasks created after the plan was made; banners show when either applies.

### Ownership rules

- The first owner is the primary owner.
- Shares are optional. Shares that are set must be 0–100 and add up to at most 100. The agent enforces this; the UI shows a warning.
- `isMine(task)` is true when you are any of the owners. All the "you" views (My Tasks, Waiting on You, You're Waiting On, Focus) use this.
- Blocker views are computed from `blockedBy` edges between tasks, as in V1. A dependent or blocker task counts as "someone else's" when you are not one of its owners.

### Migration and safety

| Situation | Behaviour |
|---|---|
| First V2 launch, no `tracker-v2.json` | V2 reads `tracker.json`, decodes it with the tolerant decoders (`ownerId` → `[Ownership]`, missing email and attachments → defaults), then writes `tracker-v2.json`. |
| `tracker-v2.json` can't be decoded | It is copied to `tracker-v2.unreadable-<timestamp>.json` before V2 starts fresh, so data is never silently lost. |
| V1 still in use | V1 keeps using `tracker.json`. The two versions never write each other's files. |

## Agent

### Input [V2]

The first user turn contains these parts:

```
[ text: meeting title, date, "Attached images: N", notes (or "(no text — read the attached images)") ]
[ text: "Image 1: <name>" ] [ inlineData: image/jpeg base64 ]
[ text: "Image 2: <name>" ] [ inlineData: ... ]
```

`ImageLoader` prepares each image:

- Downscales it so the longest side is at most 2000 px.
- Flattens transparency onto white.
- Encodes it as JPEG at quality 0.85.

This keeps requests small; a typical screenshot is 100–400 KB. The same JPEGs are written to `attachments/<meeting-id>/` when you apply.

### Loop

Unchanged from V1. It runs at most 30 steps and appends the model's content verbatim, which keeps thought signatures intact. Tool errors are returned to the model so it can correct its call. The run ends when the model calls `finish` or stops calling tools.

### Tools

| Tool | V2 change |
|---|---|
| `search_tasks(query?, owner?, include_closed?)` | `owner` matches any owner. Results include `owners[]`. |
| `get_task` | Returns `owners[]`. |
| `create_task(title, owners[], …)` | `owners` is required: `[{name, share_percent?, responsibility?}]`. |
| `update_task(task_key, owners[]?, …)` | `owners` replaces the whole owner list. |
| `create_task` / `update_task` `estimate_minutes` | Integer from 1 to 2400, clamped to at least 5. Required on create. Prompt rule 8 asks for hands-on effort, not calendar time. |
| `add_dependency`, `remove_dependency`, `add_person`, `finish` | Unchanged. |

`parseOwners` checks each owner before a change is staged:

1. Every name resolves to a known or pending person. Otherwise it returns "Unknown person… call add_person first".
2. Duplicate owners are removed.
3. Each share must be 0–100, and the shares must add up to at most 100.
4. It also accepts a plain string or a list of strings, to cope with models that ignore the schema, and a legacy `owner` argument.

### Prompt additions [V2]

- Read images as part of the notes. In the evidence field, say which image a change came from.
- Shared work lists every owner with a responsibility. Add `share_percent` only when the split is stated or clearly implied.
- Prefer separate tasks when the parts are separate deliverables with separate deadlines.

### Verified behaviour

The test used `gemini-3.5-flash-lite` with an image-only input (a handwritten board) and the V2 tool schema. The model:

1. Searched for existing tasks.
2. Called `add_person` for Priya.
3. Created "Eval dashboard" with owners Rahul 70% (frontend) and Vaibhav 30% (metrics API), due on the correct Friday.
4. Created Priya's task and the urgent GPU-quota task.
5. Linked Priya's task as blocked by the GPU-quota task.
6. Called `finish`.

## Email [V2]

```
EmailRequest(personId, taskIds?) ──► EmailComposerView
    tasks   = person's open tasks (+ any pre-selected closed ones)
    body    = greeting, optional note, numbered tasks
              (status · due · priority, "Your part: 70% – frontend",
               "Shared with: …", details, "Waiting on: …", "Others waiting on this: …")
    Open in Mail App ─► mailto:<to>?subject=…&body=…  ─► NSWorkspace.open
                        └─ on success: Store.recordEmailShare(person, email, tasks)
                              • saves Person.email
                              • adds an "Emailed to …" note to each task
    Copy Text        ─► NSPasteboard
```

Design rules:

- **Nothing is sent automatically.** The app only builds a draft. You review it and press Send in your mail client.
- The agent cannot send email, because there is no tool for it.
- The address is saved only after you open a draft for that person. It can also be edited in People.
- Email addresses are checked with a simple regex before Open in Mail App is enabled.

## Gemini calls

| Call site | Feature label | Request | Response used |
|---|---|---|---|
| `MeetingAgent.run` (Agent.swift) | `meeting_agent` | System prompt + conversation + tool declarations, `thinkingConfig.includeThoughts`. One request per step, at most 30. | `functionCall` parts are executed as tools. Text is used as a fallback summary. `thought` parts are collected as "Step n: …" in `reasoning`. The whole content is echoed back to keep thought signatures. |
| `TimeEstimator.suggest` (FocusTimer.swift) | `time_estimate` | One prompt with task title, owners and details. `responseMimeType: application/json`, `includeThoughts`. | `{minutes, reason}` from the non-thought text; thought parts become `EstimateInfo.thoughts` |
| `GeminiClient.listModels` | `list_models` | GET `/models` | Model names, used by Settings and `pickDefault` |

**Where estimates come from:** for `create_task`, `estimate_minutes` and `estimate_reason` are required. For `update_task` they're optional, and the reason is stored only when minutes are given. `Store.apply` turns them into `EstimateInfo(source: .meetingAgent, model, meetingTitle)`. The ✨ button and Plan My Day's "Estimate with Gemini" store the estimator's `EstimateInfo(source: .estimateButton)`. Changing the minutes by hand keeps `estimateInfo`, so the UI can show "you changed it".

**Usage log:** `GeminiUsage.shared` is thread-safe with an NSLock and is written to disk after each call. It records feature, model, HTTP status (0 = network error) and `usageMetadata` token counts (prompt, candidates, thoughts). It never records prompts or responses. It posts `.geminiUsageChanged`, which refreshes Settings.

**Verified:** in a sandbox run on a copy of real data, `gemini-3.5-flash-lite` made 4 calls, created 4 tasks, each with an estimate and a reason, and returned no thoughts. `gemini-3.5-flash` made 6 calls and returned 6 thought summaries (≈6.5k characters) saved on the meeting. The log recorded 10 agent calls and 1 estimator call.

## Windows port

[windows/](windows/) is an Electron port of the same design. Each Swift file has a JavaScript counterpart:

| macOS (Swift) | Windows (JavaScript) |
| --- | --- |
| Models.swift, Store.swift | src/model.js |
| Planner.swift | src/planner.js |
| Agent.swift, TimeEstimator | src/agent.js |
| FocusTimer.swift | src/timer.js |
| Gemini.swift (REST client, usage log) | main.cjs |
| Keychain | Electron `safeStorage` (Windows DPAPI) in main.cjs |
| SwiftUI views | src/ui/*.js (Preact + htm, no build step) |

The UI process has no Node.js access. It talks to the main process only through the small API in `preload.cjs`. The API key never reaches the UI. The JSON file matches the Swift encoder exactly: uppercase UUIDs, ISO-8601 dates without milliseconds, and the planner's `credited` map stored as a flat `[id, minutes, …]` array. Day plans use the same algorithm, and produce the same blocks for the same data and time. Plan reminders are in-app notifications, so they need Momentum to be running. `windows/test/core.test.js` covers the logic.

## External dependencies

| Dependency | Details |
|---|---|
| Gemini REST API | `generateContent` with text and `inlineData` parts |
| Notifications | `UserNotifications` for the "Time's up" alert. Permission is requested on the first timer start. |
| Mail | Default mail client via a `mailto:` URL. Nothing is sent from the app. |
| Third-party packages | None |
