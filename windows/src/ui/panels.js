// Meetings, People, Recently Deleted, Settings (Gemini key, quota, usage), email drafts and meeting-notes intake.
import { html, useState, useEffect, useRef, useApp, cx, Modal, Empty, purgePrompt } from './core.js';
import { MeetingAgent } from '../agent.js';
import { taskKey, isOpen, isOverdue, minutesText, shortDate, dateTime, friendly, ymd, parseYmd, uuid, statusLabel, priorityRank, startOfDay } from '../model.js';

// ---------------------------------------------------------------- Meetings

export function MeetingsView() {
  const app = useApp();
  const { store } = app;
  const meetings = store.data.meetings;
  const sel = meetings.find((m) => m.id === app.selectedMeetingId) ?? meetings[0];
  if (!meetings.length) return html`<div class="page"><div class="page-head"><h1>Meetings</h1></div><${Empty} icon="💬" title="No meetings yet" message="Processed notes are kept here for reference." /></div>`;
  return html`
    <div class="page split">
      <div class="master">
        <div class="page-head"><h1>Meetings</h1></div>
        <div class="list">${meetings.map((m) => html`
          <div class=${cx('row', sel?.id === m.id && 'selected')} onClick=${() => app.openMeeting(m.id)}>
            <div class="row-main"><div class="row-title">${m.title}</div>
              <div class="row-meta"><span>${shortDate(m.date)}</span><span>${m.changeCount} change${m.changeCount === 1 ? '' : 's'}</span></div></div>
          </div>`)}</div>
      </div>
      ${sel && html`<${MeetingDetail} key=${sel.id} meeting=${sel} />`}
    </div>`;
}

function MeetingDetail({ meeting: m }) {
  const app = useApp();
  const { store } = app;
  const [images, setImages] = useState([]);
  useEffect(() => {
    let alive = true;
    Promise.all(m.attachments.map((n) => window.momentum.attachmentURL(m.id, n))).then((urls) => { if (alive) setImages(urls.filter(Boolean)); });
    return () => { alive = false; };
  }, [m.id]);
  const tasks = store.tasks.filter((t) => t.meetingIds.includes(m.id));
  return html`
    <div class="detail wide">
      <div class="detail-head"><h2 class="grow">${m.title}</h2>
        <button class="danger small" onClick=${() => app.confirm({
          title: `Delete the record of “${m.title}”?`, message: 'Tasks created from it stay. Only the stored notes and images are removed.', button: 'Delete…',
          confirmTitle: 'Are you sure?', confirmMessage: "The notes and images can't be recovered.", confirmButton: 'Delete Record',
          action: () => { store.deleteMeeting(m.id); window.momentum.deleteAttachments(m.id); },
        })}>Delete Record…</button></div>
      <div class="muted small">${shortDate(m.date)} · processed ${dateTime(m.processedAt)}${m.model ? ` · ✨ ${m.model} · ${m.geminiCalls} Gemini call${m.geminiCalls === 1 ? '' : 's'}` : ''}</div>
      ${m.summary && html`<h3>Summary</h3><div class="card pre">${m.summary}</div>`}
      ${m.reasoning && html`<details class="card"><summary>Gemini's reasoning</summary><pre class="thoughts">${m.reasoning}</pre></details>`}
      ${tasks.length > 0 && html`<h3>Tasks (${tasks.length})</h3><div class="card">${tasks.map((t) => html`
        <div class="dep-row"><button class="link" onClick=${() => app.selectTask(t.id)}>${taskKey(t)} · ${t.title}</button>
          ${t.estimateInfo && html`<span class="muted small">~${minutesText(t.estimateInfo.minutes)}${t.estimateInfo.reason ? ` — ${t.estimateInfo.reason}` : ''}</span>`}</div>`)}</div>`}
      ${images.length > 0 && html`<h3>Images</h3><div class="thumbs">${images.map((u) => html`<img src=${u} />`)}</div>`}
      <h3>Notes</h3><div class="card pre">${m.text || '(no text)'}</div>
    </div>`;
}

// ---------------------------------------------------------------- People

export function PeopleView() {
  const app = useApp();
  const { store } = app;
  const [name, setName] = useState('');
  const add = () => { if (name.trim()) { store.addPerson(name.trim()); setName(''); } };
  return html`
    <div class="page">
      <div class="page-head"><h1>People</h1><div class="grow"></div>
        <input placeholder="Name" value=${name} onInput=${(e) => setName(e.target.value)} onKeyDown=${(e) => e.key === 'Enter' && add()} />
        <button onClick=${add} disabled=${!name.trim()}>＋ Add Person</button></div>
      <div class="muted small pad">Aliases help the agent match names from transcripts (e.g. “VS”, nicknames, common misspellings). Separate them with commas.</div>
      <div class="list">${store.people.map((p) => html`<${PersonRow} key=${p.id} person=${p} />`)}</div>
    </div>`;
}

function PersonRow({ person: p }) {
  const app = useApp();
  const { store } = app;
  const open = store.openTasksOf(p.id).length;
  return html`
    <div class="row person-row">
      <div class="row-main">
        <div class="hstack">
          <input class="name-input" value=${p.name} onChange=${(e) => e.target.value.trim() && store.updatePerson(p.id, (x) => { x.name = e.target.value.trim(); })} />
          ${p.isMe && html`<span class="badge on">Me</span>`}
          <span class="muted small">${open} open</span>
        </div>
        <div class="hstack mt">
          <input class="grow small" placeholder="Aliases" value=${p.aliases.join(', ')}
            onChange=${(e) => store.updatePerson(p.id, (x) => { x.aliases = e.target.value.split(',').map((s) => s.trim()).filter(Boolean); })} />
          <input class="grow small" placeholder="Email" value=${p.email} onChange=${(e) => store.updatePerson(p.id, (x) => { x.email = e.target.value.trim(); })} />
        </div>
      </div>
      <div class="vstack">
        <button class="small" onClick=${() => app.openEmail(p.id)} disabled=${!open}>✉ Email tasks…</button>
        ${!p.isMe && html`<button class="small" onClick=${() => store.setMe(p.id)}>This is me</button>`}
        ${!p.isMe && html`<button class="small danger" onClick=${() => app.confirm({
          title: `Delete ${p.name}?`, message: 'They are removed as owner from all tasks.', button: 'Delete…',
          confirmTitle: 'Are you sure?', confirmMessage: `${p.name} will be removed from every task.`, confirmButton: 'Delete Person',
          action: () => store.deletePerson(p.id),
        })}>Delete…</button>`}
      </div>
    </div>`;
}

// ---------------------------------------------------------------- Recently Deleted

export function DeletedView() {
  const app = useApp();
  const { store } = app;
  const tasks = store.deletedTasks;
  return html`
    <div class="page">
      <div class="page-head"><h1>Recently Deleted</h1><div class="grow"></div>
        ${tasks.length > 0 && html`<button class="danger" onClick=${() => app.confirm(purgePrompt(tasks, () => store.purgeTasks(tasks.map((t) => t.id))))}>Empty…</button>`}</div>
      <div class="list">
        ${!tasks.length && html`<${Empty} icon="🗑" title="Nothing deleted" message="Tasks you delete stay here until you delete them permanently." />`}
        ${tasks.map((t) => html`
          <div class="row" key=${t.id}>
            <div class="row-main"><div class="row-title"><span class="key">${taskKey(t)}</span> ${t.title}</div>
              <div class="row-meta"><span>🗓 Deleted ${dateTime(t.deletedAt)}</span><span>${store.ownerName(t)}</span><span>${statusLabel(t.status)}</span></div></div>
            <button class="small" onClick=${() => store.restoreTask(t.id)}>↩ Restore</button>
            <button class="small danger" onClick=${() => app.confirm(purgePrompt([t], () => store.purgeTasks([t.id])))}>Delete Permanently…</button>
          </div>`)}
      </div>
    </div>`;
}

// ---------------------------------------------------------------- Settings

const FEATURES = {
  meeting_agent: 'Process meeting notes (one call per agent step)',
  time_estimate: 'Suggest time for a task',
  list_models: 'List models (key check / auto-pick)',
};

/** Midnight Pacific time (when the free daily quota resets), as a Date. */
function lastPacificMidnight(now = new Date()) {
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-US', { timeZone: 'America/Los_Angeles', hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit' })
    .formatToParts(now).map((x) => [x.type, x.value]));
  const sinceMidnight = ((+parts.hour * 60 + +parts.minute) * 60 + +parts.second) * 1000 + now.getMilliseconds();
  return new Date(now.getTime() - sinceMidnight);
}

export function SettingsModal({ onClose }) {
  const app = useApp();
  const { store } = app;
  const [hasKey, setHasKey] = useState(false);
  const [fromEnv, setFromEnv] = useState(false);
  const [key, setKey] = useState('');
  const [keyMsg, setKeyMsg] = useState('');
  const [busy, setBusy] = useState(false);
  const [model, setModelState] = useState(store.prefs.get('geminiModel', ''));
  const [models, setModels] = useState([]);
  const [usage, setUsage] = useState([]);
  const refreshUsage = () => window.momentum.getUsage().then(setUsage);
  useEffect(() => {
    window.momentum.hasKey().then(setHasKey);
    window.momentum.keyFromEnv().then(setFromEnv);
    refreshUsage();
    const un = app.onUsage(refreshUsage);
    return un;
  }, []);
  const setModel = (m) => { setModelState(m); store.prefs.set('geminiModel', m.trim()); };
  const saveKey = async () => {
    setBusy(true); setKeyMsg('');
    try { await window.momentum.setKey(key); setHasKey(true); setFromEnv(false); setKey(''); setKeyMsg('Key works and is saved (encrypted for your Windows account).'); }
    catch (e) { setKeyMsg(e.message); }
    setBusy(false);
  };
  const loadModels = async () => {
    setBusy(true);
    try { setModels(await window.momentum.listModels()); } catch (e) { setKeyMsg(e.message); }
    setBusy(false);
  };

  return html`
    <${Modal} title="Settings" icon="⚙️" width=${640} onClose=${onClose} footer=${html`<div class="grow"></div><button class="primary" onClick=${onClose}>Done</button>`}>
      <h3>Gemini</h3>
      <div class="card">
        ${hasKey ? html`<div class="hstack"><span class="grow">🔑 API key ${fromEnv ? 'from the GEMINI_API_KEY environment variable' : 'saved'}</span>
            ${!fromEnv && html`<button class="small" onClick=${async () => { await window.momentum.removeKey(); setHasKey(false); setModels([]); }}>Remove</button>`}</div>`
          : html`<div class="hstack"><input class="grow" type="password" placeholder="Paste your Gemini API key" value=${key} onInput=${(e) => setKey(e.target.value)} />
            <button class="primary" disabled=${!key.trim() || busy} onClick=${saveKey}>${busy ? 'Checking…' : 'Save Key'}</button></div>
            <div class="muted small">Get a free key at <a href="https://aistudio.google.com/apikey" target="_blank">aistudio.google.com/apikey</a>. It's stored encrypted and only sent to Google.</div>`}
        ${keyMsg && html`<div class="small mt">${keyMsg}</div>`}
        <div class="hstack mt">
          <label class="small">Model</label>
          <input class="grow" list="models" placeholder="auto (newest Flash)" value=${model} onChange=${(e) => setModel(e.target.value)} />
          <datalist id="models">${models.map((m) => html`<option value=${m} />`)}</datalist>
          <button class="small" disabled=${!hasKey || busy} onClick=${loadModels}>${models.length ? `${models.length} models` : 'Load Models'}</button>
        </div>
      </div>

      <h3>You</h3>
      <div class="card hstack">
        <label class="small">I am</label>
        <select value=${store.me?.id} onChange=${(e) => store.setMe(e.target.value)}>${store.people.map((p) => html`<option value=${p.id}>${p.name}</option>`)}</select>
        <span class="muted small">Tasks owned by this person count as yours.</span>
      </div>

      <${QuotaSection} usage=${usage} model=${model} />
      <${UsageSection} usage=${usage} />

      <h3>Data</h3>
      <div class="card">
        <div class="small muted">${app.dataPath}</div>
        <div class="hstack mt wrap">
          <button class="small" onClick=${() => window.momentum.showDataFolder()}>Open Data Folder</button>
          <button class="small" onClick=${() => window.momentum.exportData()}>Export…</button>
          <button class="small" onClick=${() => app.confirm({
            title: 'Import a data file?', message: 'It replaces all tasks, people, meetings and plans in this app. Your current data is backed up in the data folder first.', button: 'Import…',
            confirmTitle: 'Replace your data?', confirmMessage: 'Everything currently in Momentum on this computer is replaced by the imported file.', confirmButton: 'Choose File…',
            action: async () => { try { const raw = await window.momentum.importData(); if (raw) { store.replaceAll(raw); app.toast('Data imported.'); } } catch (e) { app.toast(e.message); } },
          })}>Import…</button>
        </div>
        <div class="muted small mt">The file uses the same format as Momentum for Mac (tracker-v2.json), so you can move it between computers.</div>
      </div>
    <//>`;
}

function QuotaSection({ usage, model }) {
  const { store } = useApp();
  const m = model || 'auto';
  const [rpd, setRpd] = useState(store.prefs.get(`quotaRPD.${m}`, ''));
  const [tpm, setTpm] = useState(store.prefs.get(`quotaTPM.${m}`, ''));
  useEffect(() => { setRpd(store.prefs.get(`quotaRPD.${m}`, '')); setTpm(store.prefs.get(`quotaTPM.${m}`, '')); }, [m]);
  const since = lastPacificMidnight();
  const today = usage.filter((c) => new Date(c.date) >= since && c.feature !== 'list_models');
  const todayModel = model ? today.filter((c) => c.model === model) : today;
  const tokensIn = today.reduce((n, c) => n + c.promptTokens, 0);
  const tokensOut = today.reduce((n, c) => n + c.outputTokens + c.thoughtTokens, 0);
  const limited = today.filter((c) => c.status === 429).length;
  const minuteAgo = Date.now() - 60000;
  const lastMinute = today.filter((c) => Date.parse(c.date) >= minuteAgo);
  const minuteTokens = lastMinute.reduce((n, c) => n + c.promptTokens + c.outputTokens + c.thoughtTokens, 0);
  const nextReset = new Date(since.getTime() + 24 * 3600000);
  const rpdN = parseInt(rpd, 10), tpmN = parseInt(tpm, 10);
  const left = Number.isFinite(rpdN) ? Math.max(0, rpdN - todayModel.length) : null;
  const fmt = (n) => n.toLocaleString();
  return html`
    <h3>Gemini quota today</h3>
    <div class="card">
      <div class="kv"><span>Tokens used</span><b>${fmt(tokensIn + tokensOut)}</b><span class="muted small">${fmt(tokensIn)} in · ${fmt(tokensOut)} out</span></div>
      <div class="kv"><span>Requests</span><b>${today.length}</b><span class="muted small">${todayModel.length} on ${model || 'auto model'}</span></div>
      ${limited > 0 && html`<div class="warn small">⚠ Hit the rate limit ${limited} time${limited === 1 ? '' : 's'} today (HTTP 429).</div>`}
      <div class="kv"><span>Free requests per day</span><input class="num" type="number" min="0" placeholder="e.g. 250" value=${rpd}
        onInput=${(e) => { setRpd(e.target.value); store.prefs.set(`quotaRPD.${m}`, e.target.value); }} /></div>
      ${left != null && html`<div class="progress big"><div style=${{ width: `${Math.min(100, (todayModel.length / Math.max(1, rpdN)) * 100)}%` }}></div></div>
        <div class="small">${fmt(left)} of ${fmt(rpdN)} requests left today</div>`}
      <div class="kv"><span>Free tokens per minute</span><input class="num" type="number" min="0" placeholder="e.g. 250000" value=${tpm}
        onInput=${(e) => { setTpm(e.target.value); store.prefs.set(`quotaTPM.${m}`, e.target.value); }} /></div>
      <div class="small muted">Last minute: ${lastMinute.length} request${lastMinute.length === 1 ? '' : 's'}, ${fmt(minuteTokens)} tokens${Number.isFinite(tpmN) ? ` of ${fmt(tpmN)}` : ''}</div>
      <div class="small muted">Daily quota resets at midnight Pacific time: ${nextReset.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })} your time.</div>
      <div class="small muted mt">Google doesn't report your remaining quota to apps, so Momentum counts its own calls on this computer and compares them with the limits you enter (saved per model). Find your limits in the <a href="https://ai.google.dev/gemini-api/docs/rate-limits" target="_blank">Gemini rate limits</a> docs or AI Studio.</div>
    </div>`;
}

function UsageSection({ usage }) {
  const app = useApp();
  const since = startOfDay();
  const failed = usage.filter((c) => c.status !== 200).length;
  const last = usage[usage.length - 1];
  return html`
    <h3>Gemini usage</h3>
    <div class="card">
      <table class="usage">
        <thead><tr><th>Where</th><th>Today</th><th>All</th><th>Tokens (in / out)</th></tr></thead>
        <tbody>${Object.entries(FEATURES).map(([f, label]) => {
          const all = usage.filter((c) => c.feature === f);
          return html`<tr><td>${label}</td><td>${all.filter((c) => new Date(c.date) >= since).length}</td><td>${all.length}</td>
            <td>${all.reduce((n, c) => n + c.promptTokens, 0).toLocaleString()} / ${all.reduce((n, c) => n + c.outputTokens + c.thoughtTokens, 0).toLocaleString()}</td></tr>`;
        })}</tbody>
      </table>
      ${failed > 0 && html`<div class="small warn">${failed} call${failed === 1 ? '' : 's'} failed (rate limits, outages or network errors).</div>`}
      ${last && html`<div class="small muted">Last call: ${FEATURES[last.feature] ?? last.feature} · ${last.model} · ${dateTime(last.date)}</div>`}
      <div class="hstack mt"><span class="muted small grow">Last 2,000 calls. Retries after rate limits count as separate calls.</span>
        <button class="small" onClick=${() => app.confirm({
          title: 'Reset Gemini usage counts?', message: 'The usage log on this computer is cleared.', button: 'Reset…',
          confirmTitle: 'Are you sure?', confirmMessage: "Today's counts in the quota section start again from zero.", confirmButton: 'Reset',
          action: () => window.momentum.resetUsage(),
        })}>Reset Counts…</button></div>
    </div>`;
}

// ---------------------------------------------------------------- Email (drafts only; you send them yourself)

export function EmailModal({ personId, taskIds = [], onClose }) {
  const app = useApp();
  const { store } = app;
  const person = store.person(personId);
  const tasks = (() => {
    const list = store.openTasksOf(personId);
    for (const id of taskIds) if (!list.some((t) => t.id === id)) { const t = store.task(id); if (t) list.push(t); }
    return list;
  })();
  const sender = store.me?.name ?? '';
  const [email, setEmail] = useState(person?.email ?? '');
  const [subject, setSubject] = useState(`Your action items${sender ? ` from ${sender}` : ''} – ${new Date().toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' })}`);
  const [message, setMessage] = useState('');
  const [selected, setSelected] = useState(new Set(taskIds.length ? taskIds : tasks.map((t) => t.id)));
  const [includeDetails, setIncludeDetails] = useState(true);
  const [includeBlockers, setIncludeBlockers] = useState(true);
  const [feedback, setFeedback] = useState('');
  const valid = /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email.trim());
  const chosen = tasks.filter((t) => selected.has(t.id));

  const body = () => {
    const first = person?.name.split(' ')[0] ?? 'there';
    const lines = [`Hi ${first},`, ''];
    if (message.trim()) lines.push(message.trim(), '');
    lines.push(chosen.length === 1 ? "Here's the task on your plate:" : `Here are the ${chosen.length} tasks on your plate:`, '');
    chosen.forEach((t, i) => {
      lines.push(`${i + 1}. ${t.title}  [${taskKey(t)}]`);
      const meta = [statusLabel(t.status)];
      if (t.dueDate) meta.push(`Due ${shortDate(t.dueDate)}${isOverdue(t) ? ' (overdue)' : ''}`);
      if (priorityRank(t.priority) >= 2) meta.push(`${t.priority[0].toUpperCase() + t.priority.slice(1)} priority`);
      lines.push(`   ${meta.join(' · ')}`);
      if (includeDetails) {
        const mine = t.owners.find((o) => o.personId === personId);
        if (mine) {
          const part = [];
          if (mine.share != null) part.push(`${mine.share}% of the work`);
          if (mine.responsibility) part.push(mine.responsibility);
          if (part.length) lines.push(`   Your part: ${part.join(' – ')}`);
        }
        const others = t.owners.filter((o) => o.personId !== personId).map((o) => {
          const p = store.person(o.personId);
          if (!p) return null;
          return `${p.name}${o.share != null ? ` ${o.share}%` : ''}${o.responsibility ? ` (${o.responsibility})` : ''}`;
        }).filter(Boolean);
        if (others.length) lines.push(`   Shared with: ${others.join(', ')}`);
        if (t.details.trim()) lines.push(...t.details.trim().split('\n').map((l) => `   ${l}`));
      }
      if (includeBlockers) {
        const b = store.openBlockers(t);
        if (b.length) lines.push(`   Waiting on: ${b.map((x) => `${x.title} (${store.ownerName(x)})`).join('; ')}`);
        const d = store.openDependents(t);
        if (d.length) lines.push(`   Others waiting on this: ${d.map((x) => `${store.ownerName(x)} – ${x.title}`).join('; ')}`);
      }
      lines.push('');
    });
    lines.push('Thanks,', store.me?.name ?? '');
    return lines.join('\n');
  };

  const copy = async () => { await navigator.clipboard.writeText(body()); setFeedback('Copied to clipboard'); };
  const openMail = async () => {
    const url = `mailto:${encodeURIComponent(email.trim()).replace('%40', '@')}?subject=${encodeURIComponent(subject)}&body=${encodeURIComponent(body())}`;
    const ok = await window.momentum.openExternal(url);
    if (ok === false) { await copy(); setFeedback('No mail app responded — the email text was copied instead'); return; }
    store.recordEmailShare(personId, email.trim(), [...selected]);
    onClose();
  };
  const toggle = (id) => { const n = new Set(selected); n.has(id) ? n.delete(id) : n.add(id); setSelected(n); };

  return html`
    <${Modal} title=${`Email tasks to ${person?.name ?? '…'}`} subtitle="Opens a draft in your mail app. Nothing is sent until you press Send there." icon="✉️" width=${900} onClose=${onClose}
      footer=${html`${feedback && html`<span class="ok small">✓ ${feedback}</span>`}<div class="grow"></div>
        <button onClick=${onClose}>Cancel</button>
        <button disabled=${!chosen.length} onClick=${copy}>Copy Text</button>
        <button class="primary" disabled=${!chosen.length || !valid} onClick=${openMail}>Open in Mail App</button>`}>
      <div class="two-col">
        <div>
          <div class="field-grid">
            <label>To</label><input placeholder="name@example.com" value=${email} onInput=${(e) => setEmail(e.target.value)} />
            <label>Subject</label><input value=${subject} onInput=${(e) => setSubject(e.target.value)} />
            <label>Note</label><textarea rows="3" placeholder="Personal note (optional)" value=${message} onInput=${(e) => setMessage(e.target.value)}></textarea>
          </div>
          ${email && !valid && html`<div class="warn small">That doesn't look like an email address.</div>`}
          <label class="menu-check"><input type="checkbox" checked=${includeDetails} onChange=${() => setIncludeDetails(!includeDetails)} /> Include details & responsibilities</label>
          <label class="menu-check"><input type="checkbox" checked=${includeBlockers} onChange=${() => setIncludeBlockers(!includeBlockers)} /> Include blockers</label>
          <h3>Tasks (${selected.size} of ${tasks.length})</h3>
          ${!tasks.length && html`<div class="muted">${person?.name ?? 'This person'} has no open tasks.</div>`}
          ${tasks.map((t) => html`<label class="menu-check"><input type="checkbox" checked=${selected.has(t.id)} onChange=${() => toggle(t.id)} />
            ${taskKey(t)} · ${t.title}${t.dueDate ? html` <span class=${cx('small', isOverdue(t) ? 'overdue' : 'muted')}>Due ${friendly(t.dueDate)}</span>` : ''}</label>`)}
        </div>
        <div><div class="small muted">Preview</div><pre class="preview">${body()}</pre></div>
      </div>
    <//>`;
}

// ---------------------------------------------------------------- Process meeting notes

const MAX_PIXELS = 2000;
/** Downscales an image (File/Blob) to a JPEG of at most 2000 px on the longest side. */
async function toJpeg(blob, name) {
  const bmp = await createImageBitmap(blob);
  const scale = Math.min(1, MAX_PIXELS / Math.max(bmp.width, bmp.height));
  const canvas = new OffscreenCanvas(Math.round(bmp.width * scale), Math.round(bmp.height * scale));
  const ctx = canvas.getContext('2d');
  ctx.fillStyle = '#fff';
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  ctx.drawImage(bmp, 0, 0, canvas.width, canvas.height);
  const out = await canvas.convertToBlob({ type: 'image/jpeg', quality: 0.85 });
  const buf = new Uint8Array(await out.arrayBuffer());
  let bin = '';
  for (let i = 0; i < buf.length; i += 0x8000) bin += String.fromCharCode(...buf.subarray(i, i + 0x8000));
  return { id: uuid(), name, base64: btoa(bin), url: URL.createObjectURL(out) };
}

export function IngestModal({ onClose }) {
  const app = useApp();
  const { store } = app;
  const [, setV] = useState(0);
  const agentRef = useRef(null);
  if (!agentRef.current) agentRef.current = new MeetingAgent(() => setV((x) => x + 1));
  const agent = agentRef.current;
  const [title, setTitle] = useState('');
  const [date, setDate] = useState(ymd(new Date()));
  const [text, setText] = useState('');
  const [images, setImages] = useState([]);
  const [note, setNote] = useState('');
  const [drop, setDrop] = useState(false);
  const [applying, setApplying] = useState(false);
  const fileRef = useRef(null);
  const canRun = text.trim() || images.length;

  const addFiles = async (files) => {
    const skipped = [];
    let added = [];
    let addedText = '';
    for (const f of files) {
      if (f.type.startsWith('image/')) {
        try { added.push(await toJpeg(f, f.name || 'Pasted image')); } catch { skipped.push(f.name); }
      } else if (/\.(txt|md|markdown|vtt|srt|json)$/i.test(f.name) || f.type.startsWith('text/')) {
        addedText += `${addedText || text ? '\n\n' : ''}${await f.text()}`;
        if (!title) setTitle(f.name.replace(/\.[^.]*$/, ''));
      } else skipped.push(f.name);
    }
    if (addedText) setText((t) => t + addedText);
    if (added.length) setImages((xs) => [...xs, ...added]);
    setNote(skipped.length ? `Skipped ${skipped.join(', ')} — use text files or images.` : '');
  };

  useEffect(() => {
    const onPaste = (e) => {
      const files = [...(e.clipboardData?.files ?? [])].filter((f) => f.type.startsWith('image/'));
      if (files.length) { e.preventDefault(); addFiles(files.map((f, i) => new File([f], `Pasted image ${images.length + i + 1}`, { type: f.type }))); }
    };
    window.addEventListener('paste', onPaste);
    return () => window.removeEventListener('paste', onPaste);
  });

  const run = async () => {
    try {
      const gemini = await app.gemini();
      await agent.run({ title: title.trim(), date: parseYmd(date) ?? new Date(), text, images, store, gemini });
    } catch (e) { agent.phase = 'failed'; agent.error = e.message; setV((x) => x + 1); }
  };
  const apply = async () => {
    setApplying(true);
    const meetingId = uuid();
    try {
      const attachments = images.length ? await window.momentum.saveAttachments(meetingId, images.map((i) => ({ name: i.name, base64: i.base64 }))) : [];
      const n = store.apply(agent.changes.filter((c) => c.accepted), {
        meetingId, title: title.trim() || 'Meeting notes', date: parseYmd(date) ?? new Date(), text, summary: agent.summary, attachments,
        model: agent.model, geminiCalls: agent.geminiCalls, reasoning: agent.reasoning.join('\n\n'),
      });
      app.toast(`Applied ${n} change${n === 1 ? '' : 's'}.`);
      onClose();
    } catch (e) { app.toast(e.message); setApplying(false); }
  };
  const close = () => { if (agent.phase === 'running') agent.cancel(); onClose(); };

  const subtitle = {
    idle: 'Paste MOM, a meeting summary or a transcript, add photos/screenshots — or type an instruction like “mark T-4 done”.',
    failed: 'Paste MOM, a meeting summary or a transcript, add photos/screenshots — or type an instruction like “mark T-4 done”.',
    running: 'The agent is reading your notes and checking the tracker…',
    review: 'Review the proposed changes. Nothing is saved until you apply.',
  }[agent.phase];
  const accepted = agent.changes.filter((c) => c.accepted).length;

  let body;
  if (agent.phase === 'running') {
    body = html`<div class="agent-log">
      <div class="hstack"><span class="spinner"></span><b>Step ${agent.step} of up to ${agent.maxSteps}</b></div>
      ${agent.log.map((l) => html`<div class=${cx('log-line', l.isError && 'error')} key=${l.id}><span>${l.icon}</span> ${l.text}</div>`)}</div>`;
  } else if (agent.phase === 'review') {
    body = html`<div>
      ${agent.summary && html`<div class="card pre">${agent.summary}</div>`}
      ${agent.reasoning.length > 0 && html`<details class="card"><summary>Gemini's reasoning (${agent.reasoning.length} step${agent.reasoning.length === 1 ? '' : 's'})</summary><pre class="thoughts">${agent.reasoning.join('\n\n')}</pre></details>`}
      ${!agent.changes.length && html`<${Empty} icon="🤷" title="No changes proposed" message="The agent didn't find anything to add or update." />`}
      ${agent.changes.map((c) => { const d = agent.describe(c); return html`
        <label class=${cx('proposal', !c.accepted && 'off')} key=${c.id}>
          <input type="checkbox" checked=${c.accepted} onChange=${(e) => agent.setAccepted(c.id, e.target.checked)} />
          <span class="proposal-icon">${d.icon}</span>
          <div class="grow"><div><b>${d.title}</b></div>${d.detail && html`<div class="small">${d.detail}</div>`}
            ${c.kind === 'createTask' && c.draft.estimateReason && html`<div class="small muted">⏱ ${c.draft.estimateReason}</div>`}
            ${c.evidence && html`<div class="small muted">“${c.evidence}”</div>`}</div>
        </label>`; })}
      <details class="mt"><summary class="small muted">Agent log (${agent.log.length})</summary>
        ${agent.log.map((l) => html`<div class=${cx('log-line', l.isError && 'error')} key=${l.id}><span>${l.icon}</span> ${l.text}</div>`)}</details>
    </div>`;
  } else {
    body = html`<div class=${cx('ingest', drop && 'drop')} onDragOver=${(e) => { e.preventDefault(); setDrop(true); }} onDragLeave=${() => setDrop(false)}
      onDrop=${(e) => { e.preventDefault(); setDrop(false); addFiles([...e.dataTransfer.files]); }}>
      ${agent.phase === 'failed' && html`<div class="banner warn">${agent.error}</div>`}
      <div class="hstack">
        <input class="grow" placeholder="Meeting title (e.g. Weekly ASR sync)" value=${title} onInput=${(e) => setTitle(e.target.value)} />
        <input type="date" value=${date} onInput=${(e) => setDate(e.target.value)} />
        <button onClick=${() => fileRef.current.click()} title="Text files (.txt, .md, .vtt, .srt) or images">Import Files…</button>
        <input ref=${fileRef} type="file" multiple hidden accept=".txt,.md,.markdown,.vtt,.srt,.json,text/*,image/*" onChange=${(e) => { addFiles([...e.target.files]); e.target.value = ''; }} />
      </div>
      <textarea class="notes-input" placeholder="Paste notes or transcript here… (paste or drop images too)" value=${text} onInput=${(e) => setText(e.target.value)}></textarea>
      ${images.length > 0 && html`<div class="thumbs">${images.map((img) => html`
        <div class="thumb" key=${img.id}><img src=${img.url} title=${img.name} /><button class="icon-btn" title="Remove" onClick=${() => setImages(images.filter((x) => x.id !== img.id))}>✕</button></div>`)}</div>`}
      ${note && html`<div class="warn small">${note}</div>`}
    </div>`;
  }

  return html`
    <${Modal} title="Process Meeting Notes" subtitle=${subtitle} icon="🪄" width=${900} onClose=${close}
      footer=${html`
        ${agent.phase === 'review' ? html`<span class="muted small">${accepted} of ${agent.changes.length} selected</span>` : html`<span class="muted small">${images.length ? `${images.length} image${images.length === 1 ? '' : 's'} attached` : ''}</span>`}
        <div class="grow"></div>
        ${agent.phase === 'running' && html`<button onClick=${() => agent.cancel()}>Stop</button>`}
        ${agent.phase === 'review' && html`<button onClick=${() => { agent.reset(); setV((x) => x + 1); }}>Back</button>`}
        <button onClick=${close}>Cancel</button>
        ${(agent.phase === 'idle' || agent.phase === 'failed') && html`<button class="primary" disabled=${!canRun} onClick=${run}>🪄 Process</button>`}
        ${agent.phase === 'review' && html`<button class="primary" disabled=${!accepted || applying} onClick=${apply}>Apply ${accepted} Change${accepted === 1 ? '' : 's'}</button>`}`}>
      ${body}
    <//>`;
}
