# Momentum for Windows

Momentum for Windows has the same features as the Mac app:
- Plan My Day
- focus timer
- Recently Deleted with double confirmation
- meeting notes processed by Gemini, with review before apply
- suggested time with Gemini's reasons
- search, filter and sort
- email drafts
- Gemini usage and quota

It's built with Electron.

## Install

1. Download one of the installers:
   - `Momentum-Setup-2.0.0-x64.exe` for most PCs.
   - `Momentum-Setup-2.0.0-arm64.exe` for ARM PCs, such as Surface Pro X or Snapdragon laptops.
   - `Momentum-Setup-2.0.0.exe` contains both and picks the right one.
2. Run it. The installer isn't code-signed, so Windows SmartScreen may say "Windows protected your PC". Click **More info**, then **Run anyway**.
3. Open Momentum from the Start menu, go to **Settings**, and paste your Gemini API key.

If you'd rather not install anything, the portable `Momentum-2.0.0-win-x64-portable.zip` works too: unzip it and run `Momentum.exe`.

## Where things are stored

| What | Where |
| --- | --- |
| Tasks, people, meetings, plans | `%APPDATA%\Momentum\tracker-v2.json` |
| Meeting images | `%APPDATA%\Momentum\attachments\` |
| Gemini usage log | `%APPDATA%\Momentum\gemini-usage.json` |
| API key | `%APPDATA%\Momentum\gemini-key.bin`, encrypted with Windows DPAPI. Only your Windows account can read it. |

You can also set the key through the `GEMINI_API_KEY` environment variable. A key saved in Settings takes priority over it.

**Moving data between Mac and Windows:** the file format is the same as the Mac app's. In **Settings → Data**, use **Export…** on one computer and **Import…** on the other. Import backs up the current file first.

## Differences from the Mac app

- Plan reminders appear only while Momentum is open. The Mac app schedules them with macOS, so they show even when it's closed.
- Shortcuts use Ctrl instead of ⌘: Ctrl+Shift+N processes notes, Ctrl+, opens Settings, Ctrl+R re-plans.
- When the timer ends, the taskbar button flashes and a short chime plays.

## Build

The build needs Node.js 20 or later. Windows installers can be built on a Mac or Linux machine.

```bash
cd windows
npm install
npm start            # run it locally (on a Mac it uses "~/Library/Application Support/Momentum Windows", not the Mac app's data)
npm test             # logic tests; MOMENTUM_TEST_DATA=/path/to/tracker-v2.json also tests against real data
npm run dist:win     # installers and portable zips in windows/dist/
```

If GitHub downloads are blocked on your network, `npm install` can't fetch Electron. To work around it:
1. Download `electron-v<version>-win32-x64.zip` (and `-arm64`) from another mirror.
2. Check each file against `node_modules/electron/checksums.json`.
3. Build with `npx electron-builder --win nsis zip --x64 --arm64 -c.electronDist=<folder with the zips>`.
4. Set `ELECTRON_BUILDER_BINARIES_MIRROR` so electron-builder can download NSIS.

## Code

| File | Role |
| --- | --- |
| `main.cjs` | Window and menu; reads and writes the data file; stores the API key; makes Gemini REST calls and logs usage |
| `preload.cjs` | The only bridge between the UI and the main process |
| `src/model.js` | Data model, Mac-compatible JSON, store and its changes |
| `src/planner.js` | Plan My Day scheduler (same algorithm as Planner.swift) |
| `src/agent.js` | Meeting-notes agent (Gemini function calling, 8 tools) and time estimates |
| `src/timer.js` | Focus timer |
| `src/ui/` | Screens (Preact + htm, no build step) |
| `test/core.test.js` | Tests |
