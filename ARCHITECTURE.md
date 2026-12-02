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
| `Gemini.swift` | Keychain and the REST client. **[V2]** Errors for 404, 429 and 503 tell you to switch model. |
| `Agent.swift` | The agent loop and tools. **[V2]** Images in the first user turn, an `owners[]` tool schema, ownership validation and updated prompt rules. |
| `IngestView.swift` | **[V2]** `ImageLoader` (downscale and JPEG encode), image strip, Import Files (multiple text and image files), Paste Image, drop zone. |
| `EmailComposerView` (in `EmailView.swift`) | **[V2]** Pick tasks, preview, then open a mailto draft or copy the text. |
| `TaskViews.swift` | **[V2]** Owners editor (picker, %, responsibility, email, remove, add, split evenly); rows show "Rahul 70%, You 30%"; email buttons on section headers. |
| `ContentView.swift` | **[V2]** Others' Tasks grouped by first owner who isn't you, with section IDs set to person IDs for email. |
| `OtherViews.swift` | **[V2]** Meeting image gallery, email field in People, Email tasks… action. |
| `App.swift`, `build.sh`, `scripts/` | Unchanged from V1. |

## Data model

```
StoreData                                   (tracker-v2.json)
├── people:   [Person]       id, name, aliases[], isMe, email [V2]
├── tasks:    [TrackedTask]  id, number → "T-12", title, details,
│                            owners: [Ownership] [V2]   ← replaces ownerId
│                                └ personId, share: Int? (0–100), responsibility
│                            status, priority, dueDate?, blockedBy: [task id],
│                            meetingIds[], notes[], timestamps
├── meetings: [Meeting]      id, title, date, text, summary, changeCount,
│                            attachments: [file name] [V2]
└── nextNumber
```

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

## External dependencies

| Dependency | Details |
|---|---|
| Gemini REST API | `generateContent` with text and `inlineData` parts |
| Mail | Default mail client via a `mailto:` URL. Nothing is sent from the app. |
| Third-party packages | None |
