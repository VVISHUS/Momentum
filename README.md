# Momentum V2

A personal macOS task tracker that turns meeting notes into tasks. Paste minutes (MOM), a Whisperflow summary or a transcript, or attach photos and screenshots. A Gemini agent creates, updates and assigns tasks, splits ownership between people and records who is blocked on whom. You review every proposed change before anything is saved.

## What's new compared with V1

| Feature | Details |
|---|---|
| Image input | Attach whiteboard photos, screenshots of notes, chats, slides or boards. Add them with Import Files, Paste Image (⇧⌘V) or drag and drop. Images are sent to Gemini with the text and saved with the meeting. You can submit images with no text at all. |
| Multiple owners | A task can have several owners. Each owner has an optional % share and a responsibility (their part of the work). The agent fills these in when the notes state them. You can edit them in the task inspector, which also has a "Split evenly" button. |
| Email tasks to a person | Drafts an email with a person's tasks, including their share and part, blockers and details. It opens in your default mail app, where you review it and press Send yourself. Nothing is ever sent automatically. The agent has no email tool. |
| Saved email addresses | The address is saved to the person the first time you email them, and filled in next time. You can also edit it in People. |
| Separate data file | V2 uses `tracker-v2.json`. On first launch it imports V1's `tracker.json`. V1's file is never modified. |

## Build and run

```bash
cp .env.example .env  # optional: local settings, gitignored
./build.sh            # builds dist/Momentum.app
./build.sh --install  # also copies it to /Applications (replacing V1 there)
open dist/Momentum.app
```

Requirements:

- macOS 14 or later.
- Swift toolchain. Command Line Tools are enough; Xcode is not needed.
- `build.sh` compiles against the macOS 26.5 SDK.

## Setup

1. Open **Settings** (⌘,) and paste your Gemini API key. It is stored in the macOS Keychain. If you already used V1, the key carries over. Alternatively, put it in `.env` as `GEMINI_API_KEY` and run `./build.sh --set-key`. Never commit `.env`; `.gitignore` excludes it.
2. Choose a model. `gemini-3.5-flash-lite` has been tested end to end, including with image input.
3. Under **You**, check your name and add aliases.

Each new build asks once for Keychain access. Click **Always Allow**.

## Using it

### Processing notes

1. Press ⇧⌘N.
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

### Views

| View | Shows |
|---|---|
| Focus | Who is waiting on you → overdue and due this week → in progress → waiting on others → up next |
| My Tasks | Tasks where you are any of the owners |
| Waiting on You | Your open tasks that someone else's task is blocked by |
| You're Waiting On | Your open tasks blocked by a task you don't own |
| Others' Tasks | Teammates' open tasks grouped by person, with email buttons |
| Meetings | Processed notes, attached images (click to open), the agent's summary and the tasks each meeting touched |
| People | Names, aliases, email addresses and open-task counts |

## Data

Data is stored in `~/Library/Application Support/Momentum/`:

| Path | Contents |
|---|---|
| `tracker-v2.json` | All V2 data |
| `attachments/<meeting-id>/` | Images saved with each meeting, as downscaled JPEGs |
| `tracker.json` | V1 data. Only read once, on V2's first launch. |

See [ARCHITECTURE.md](ARCHITECTURE.md) for internals.
