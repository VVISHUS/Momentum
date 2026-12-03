// Electron main process: window, data file, API key storage, Gemini REST calls and the usage log.
const { app, BrowserWindow, ipcMain, safeStorage, shell, dialog, Menu } = require('electron');
const path = require('node:path');
const fs = require('node:fs');
const os = require('node:os');

app.setName('Momentum');
if (process.platform === 'win32') app.setAppUserModelId('org.momentum.tracker'); // needed for Windows toasts

/**
 * Data folder. Windows: %APPDATA%\Momentum (same file names as the Mac app's
 * ~/Library/Application Support/Momentum). On a Mac, a separate "Momentum Windows" folder is used so a
 * test run never touches the native Mac app's data. MOMENTUM_DATA_DIR overrides both.
 */
const DATA_DIR = process.env.MOMENTUM_DATA_DIR
  || path.join(app.getPath('appData'), process.platform === 'darwin' ? 'Momentum Windows' : 'Momentum');
fs.mkdirSync(DATA_DIR, { recursive: true });
app.setPath('userData', path.join(DATA_DIR, 'electron')); // keep Chromium's cache out of the data folder root

const DATA_FILE = path.join(DATA_DIR, 'tracker-v2.json');
const V1_FILE = path.join(DATA_DIR, 'tracker.json');
const USAGE_FILE = path.join(DATA_DIR, 'gemini-usage.json');
const KEY_FILE = path.join(DATA_DIR, 'gemini-key.bin');
const ATTACH_DIR = path.join(DATA_DIR, 'attachments');

function writeAtomic(file, text) {
  const tmp = `${file}.tmp-${process.pid}`;
  fs.writeFileSync(tmp, text);
  fs.renameSync(tmp, file);
}

// ---------------------------------------------------------------- Data file

function loadData() {
  for (const file of [DATA_FILE, V1_FILE]) {
    if (!fs.existsSync(file)) continue;
    try {
      return { raw: JSON.parse(fs.readFileSync(file, 'utf8')), imported: file === V1_FILE };
    } catch (e) {
      if (file === DATA_FILE) {
        // Never overwrite a file we failed to read: keep a copy before starting fresh.
        fs.copyFileSync(file, path.join(DATA_DIR, `tracker-v2.unreadable-${Math.floor(Date.now() / 1000)}.json`));
        return { raw: null, warning: `Your data file couldn't be read (${e.message}). A backup was kept in the data folder.` };
      }
    }
  }
  return { raw: null };
}

// ---------------------------------------------------------------- API key (DPAPI on Windows, Keychain on macOS)

function loadKey() {
  try {
    if (fs.existsSync(KEY_FILE)) {
      const buf = fs.readFileSync(KEY_FILE);
      return safeStorage.isEncryptionAvailable() ? safeStorage.decryptString(buf) : '';
    }
  } catch { /* fall through */ }
  return process.env.GEMINI_API_KEY || '';
}
function saveKey(key) {
  if (!safeStorage.isEncryptionAvailable()) throw new Error('Secure storage is not available on this computer.');
  writeAtomic(KEY_FILE, safeStorage.encryptString(key.trim()));
}

// ---------------------------------------------------------------- Usage log (same format as the Mac app)

let usage = [];
try { usage = JSON.parse(fs.readFileSync(USAGE_FILE, 'utf8')); if (!Array.isArray(usage)) usage = []; } catch { usage = []; }
const isoNow = () => new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');

function record(feature, model, status, meta) {
  usage.push({
    id: crypto.randomUUID().toUpperCase(), date: isoNow(), feature, model, status,
    promptTokens: meta?.promptTokenCount ?? 0, outputTokens: meta?.candidatesTokenCount ?? 0, thoughtTokens: meta?.thoughtsTokenCount ?? 0,
  });
  if (usage.length > 2000) usage = usage.slice(-2000);
  try { writeAtomic(USAGE_FILE, JSON.stringify(usage)); } catch { /* not critical */ }
  for (const w of BrowserWindow.getAllWindows()) w.webContents.send('usage-changed');
}

// ---------------------------------------------------------------- Gemini REST

const BASE = 'https://generativelanguage.googleapis.com/v1beta';

function describe(text, code) {
  let msg = String(text).slice(0, 300);
  try { const m = JSON.parse(text)?.error?.message; if (m) msg = m; } catch { /* raw text */ }
  const hint = [404, 429, 503].includes(code) ? ' Try a different model in Settings.' : '';
  return `Gemini error ${code}: ${msg}${hint}`;
}

async function generate(body, feature, model) {
  const key = loadKey();
  if (!key) throw new Error('Add your Gemini API key in Settings first.');
  let attempt = 0;
  for (;;) {
    let res;
    try {
      res = await fetch(`${BASE}/models/${encodeURIComponent(model)}:generateContent`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'x-goog-api-key': key },
        body: JSON.stringify(body),
        signal: AbortSignal.timeout(300000),
      });
    } catch (e) {
      record(feature, model, 0, null);
      throw new Error(`Couldn't reach Gemini: ${e.message}`);
    }
    const text = await res.text();
    if (res.status === 200) {
      let obj;
      try { obj = JSON.parse(text); } catch {
        record(feature, model, 200, null);
        throw new Error("Gemini returned a response that isn't JSON.");
      }
      record(feature, model, 200, obj.usageMetadata);
      return obj;
    }
    record(feature, model, res.status, null);
    if ([429, 500, 502, 503, 504].includes(res.status) && attempt < 3) {
      attempt++;
      await new Promise((r) => setTimeout(r, (2 << attempt) * 1000));
      continue;
    }
    throw new Error(describe(text, res.status));
  }
}

async function listModels(keyOverride) {
  const key = keyOverride || loadKey();
  if (!key) throw new Error('Add your Gemini API key in Settings first.');
  const names = [];
  let pageToken;
  do {
    const url = new URL(`${BASE}/models`);
    url.searchParams.set('pageSize', '200');
    if (pageToken) url.searchParams.set('pageToken', pageToken);
    const res = await fetch(url, { headers: { 'x-goog-api-key': key } });
    record('list_models', '-', res.status, null);
    const text = await res.text();
    if (res.status !== 200) throw new Error(describe(text, res.status));
    const obj = JSON.parse(text);
    for (const m of obj.models ?? []) {
      if ((m.supportedGenerationMethods ?? []).includes('generateContent') && m.name) names.push(m.name.replace('models/', ''));
    }
    pageToken = obj.nextPageToken;
  } while (pageToken);
  return names.filter((n) => n.startsWith('gemini')).sort();
}

/** Newest stable "flash" model, else the newest "pro". */
function pickDefault(models) {
  const version = (n) => parseFloat(n.split('-')[1]) || 0;
  const stable = models.filter((m) => !/preview|exp|lite|image|tts|audio|live/.test(m));
  const best = (re) => stable.filter((m) => re.test(m)).sort((a, b) => version(b) - version(a))[0];
  return best(/^gemini-[0-9.]+-flash$/) ?? best(/^gemini-[0-9.]+-pro$/) ?? models[0];
}

let autoModel = null;
async function resolveModel(model) {
  if (model) return model;
  if (!autoModel) autoModel = pickDefault(await listModels());
  if (!autoModel) throw new Error('No Gemini model available. Choose one in Settings.');
  return autoModel;
}

// ---------------------------------------------------------------- IPC

const handle = (name, fn) => ipcMain.handle(name, async (_e, ...args) => fn(...args));

handle('data:load', () => ({ ...loadData(), path: DATA_FILE, folder: DATA_DIR, userName: os.userInfo().username }));
handle('data:save', (json) => { writeAtomic(DATA_FILE, json); });
handle('data:showFolder', () => shell.openPath(DATA_DIR));
handle('data:export', async () => {
  const r = await dialog.showSaveDialog({ defaultPath: 'tracker-v2.json', filters: [{ name: 'JSON', extensions: ['json'] }] });
  if (r.canceled || !r.filePath) return false;
  fs.copyFileSync(DATA_FILE, r.filePath);
  return true;
});
handle('data:import', async () => {
  const r = await dialog.showOpenDialog({ properties: ['openFile'], filters: [{ name: 'Momentum data', extensions: ['json'] }] });
  if (r.canceled || !r.filePaths[0]) return null;
  const raw = JSON.parse(fs.readFileSync(r.filePaths[0], 'utf8'));
  if (!raw || !Array.isArray(raw.tasks) || !Array.isArray(raw.people)) throw new Error("That file isn't a Momentum data file.");
  // Keep the current data as a backup before replacing it.
  if (fs.existsSync(DATA_FILE)) fs.copyFileSync(DATA_FILE, path.join(DATA_DIR, `tracker-v2.before-import-${Math.floor(Date.now() / 1000)}.json`));
  return raw;
});

handle('attach:save', (meetingId, images) => {
  if (!/^[0-9A-F-]{36}$/i.test(meetingId) || !images?.length) return [];
  const dir = path.join(ATTACH_DIR, meetingId);
  fs.mkdirSync(dir, { recursive: true });
  return images.map((img, i) => {
    const base = String(img.name).replace(/\.[^.]*$/, '').replace(/[\\/:*?"<>|]/g, '-').slice(0, 60) || 'image';
    const name = `${i + 1}-${base}.jpg`;
    fs.writeFileSync(path.join(dir, name), Buffer.from(img.base64, 'base64'));
    return name;
  });
});
handle('attach:url', (meetingId, name) => {
  const file = path.join(ATTACH_DIR, path.basename(meetingId), path.basename(name));
  return fs.existsSync(file) ? `data:image/jpeg;base64,${fs.readFileSync(file).toString('base64')}` : null;
});
handle('attach:delete', (meetingId) => {
  if (/^[0-9A-F-]{36}$/i.test(meetingId)) fs.rmSync(path.join(ATTACH_DIR, meetingId), { recursive: true, force: true });
});

handle('key:has', () => !!loadKey());
handle('key:fromEnv', () => !fs.existsSync(KEY_FILE) && !!process.env.GEMINI_API_KEY);
handle('key:set', async (key) => { await listModels(key.trim()); saveKey(key); autoModel = null; return true; });
handle('key:remove', () => { fs.rmSync(KEY_FILE, { force: true }); autoModel = null; });

handle('gemini:resolveModel', (model) => resolveModel(model));
handle('gemini:generate', (body, feature, model) => generate(body, feature, model));
handle('gemini:listModels', () => listModels());

handle('usage:get', () => usage);
handle('usage:reset', () => { usage = []; fs.rmSync(USAGE_FILE, { force: true }); for (const w of BrowserWindow.getAllWindows()) w.webContents.send('usage-changed'); });

handle('open:external', (url) => {
  if (/^(mailto:|https:\/\/)/i.test(url)) return shell.openExternal(url);
  return false;
});
handle('window:attention', () => {
  const w = BrowserWindow.getAllWindows()[0];
  if (w) { w.flashFrame(true); if (w.isMinimized()) w.restore(); }
});

// ---------------------------------------------------------------- Window

function createWindow() {
  const win = new BrowserWindow({
    width: 1280, height: 820, minWidth: 900, minHeight: 600,
    title: 'Momentum',
    backgroundColor: '#f5f5f7',
    autoHideMenuBar: true,
    webPreferences: { preload: path.join(__dirname, 'preload.cjs'), contextIsolation: true, sandbox: true, nodeIntegration: false },
  });
  win.loadFile(path.join(__dirname, 'src', 'index.html'));
  win.on('focus', () => win.flashFrame(false));
  // Links never open inside the app window.
  win.webContents.setWindowOpenHandler(({ url }) => { if (/^https:\/\//.test(url)) shell.openExternal(url); return { action: 'deny' }; });
  win.webContents.on('will-navigate', (e) => e.preventDefault());
  if (!app.isPackaged && process.env.MOMENTUM_CAPTURE) devCapture(win);
}

/** Development only: run UI steps, save screenshots and console errors, then quit. */
function devCapture(win) {
  const dir = process.env.MOMENTUM_CAPTURE;
  const steps = JSON.parse(process.env.MOMENTUM_CAPTURE_STEPS || '[["start",""]]');
  const log = [];
  win.webContents.on('console-message', (e) => { if (e.level === 'error' || e.level === 'warning') log.push(`${e.level}: ${e.message}`); });
  win.webContents.on('did-finish-load', async () => {
    const wait = (ms) => new Promise((r) => setTimeout(r, ms));
    await wait(1200);
    for (const [name, js] of steps) {
      try { if (js) await win.webContents.executeJavaScript(js); } catch (e) { log.push(`step ${name}: ${e.message}`); }
      await wait(1500);
      win.webContents.invalidate();
      await wait(500);
      log.push(`${name}: ${await win.webContents.executeJavaScript("[document.querySelector('.main h1')?.textContent, document.querySelector('.inspector .key')?.textContent ?? '-', document.querySelector('.modal-title')?.textContent ?? '-'].join(' | ')")}`);
      fs.writeFileSync(path.join(dir, `${name}.png`), (await win.webContents.capturePage()).toPNG());
    }
    fs.writeFileSync(path.join(dir, 'console.txt'), log.join('\n'));
    app.quit();
  });
}

const menu = Menu.buildFromTemplate([
  ...(process.platform === 'darwin' ? [{ role: 'appMenu' }] : []),
  { label: 'File', submenu: [
    { label: 'Process Meeting Notes…', accelerator: 'CmdOrCtrl+Shift+N', click: (_m, w) => w?.webContents.send('menu', 'process') },
    { label: 'Settings…', accelerator: 'CmdOrCtrl+,', click: (_m, w) => w?.webContents.send('menu', 'settings') },
    { type: 'separator' },
    process.platform === 'darwin' ? { role: 'close' } : { role: 'quit' },
  ] },
  { role: 'editMenu' },
  { label: 'View', submenu: [
    { label: 'Re-plan from Now', accelerator: 'CmdOrCtrl+R', click: (_m, w) => w?.webContents.send('menu', 'replan') },
    { type: 'separator' }, { role: 'resetZoom' }, { role: 'zoomIn' }, { role: 'zoomOut' }, { type: 'separator' }, { role: 'togglefullscreen' },
    ...(app.isPackaged ? [] : [{ role: 'toggleDevTools' }]),
  ] },
]);

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on('second-instance', () => {
    const w = BrowserWindow.getAllWindows()[0];
    if (w) { if (w.isMinimized()) w.restore(); w.focus(); }
  });
  app.whenReady().then(() => {
    Menu.setApplicationMenu(menu);
    createWindow();
    app.on('activate', () => { if (!BrowserWindow.getAllWindows().length) createWindow(); });
  });
  app.on('window-all-closed', () => app.quit());
}
