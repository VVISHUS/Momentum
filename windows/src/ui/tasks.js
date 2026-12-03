// Task lists (search, filter, sort), task rows, the task detail panel and timer controls.
import { html, useState, useEffect, useMemo, useApp, cx, PriorityBadge, Dropdown, Empty, moveToDeletedPrompt } from './core.js';
import {
  Store, STATUSES, PRIORITIES, priorityRank, isOpen, isOverdue, taskKey, friendly, ymd, parseYmd, iso, minutesText, spentText,
  clockText, dateTime, shortDate, startOfDay, addDays, uuid,
} from '../model.js';
import { suggestEstimate } from '../agent.js';

import { CREATED, DURATION, SORTS, matchesCreated, matchesDuration, applySort, matchesQuery } from './filters.js';

// ---------------------------------------------------------------- Board

/**
 * sections: [{ id, title, tasks }]; personSections: section ids that are person ids (header offers Email).
 */
export function TaskBoard({ title, sections, emptyTitle, emptyMessage, personSections = false, canAdd = true }) {
  const app = useApp();
  const { store } = app;
  const [query, setQuery] = useState('');
  const [priorities, setPriorities] = useState(new Set());
  const [created, setCreated] = useState('any');
  const [duration, setDuration] = useState('any');
  const [sort, setSortState] = useState(() => store.prefs.get('taskSort', 'standard'));
  const setSort = (s) => { store.prefs.set('taskSort', s); setSortState(s); };

  const total = sections.reduce((n, s) => n + s.tasks.length, 0);
  const filtering = query.trim() || priorities.size || created !== 'any' || duration !== 'any';
  const shown = useMemo(() => {
    const filter = (t) => matchesQuery(store, t, query) && (!priorities.size || priorities.has(t.priority)) && matchesCreated(t, created) && matchesDuration(t, duration);
    if (sort !== 'standard') {
      // A custom sort shows one combined list (no duplicates across sections).
      const seen = new Set(), all = [];
      for (const s of sections) for (const t of s.tasks) if (!seen.has(t.id) && filter(t)) { seen.add(t.id); all.push(t); }
      return [{ id: 'sorted', title: null, tasks: applySort(all, sort) }];
    }
    return sections.map((s) => ({ ...s, tasks: s.tasks.filter(filter) })).filter((s) => s.tasks.length);
  }, [sections, query, priorities, created, duration, sort, store.data]);
  const shownCount = shown.reduce((n, s) => n + s.tasks.length, 0);
  const clear = () => { setQuery(''); setPriorities(new Set()); setCreated('any'); setDuration('any'); };
  const togglePriority = (p) => { const n = new Set(priorities); n.has(p) ? n.delete(p) : n.add(p); setPriorities(n); };

  const addTask = () => {
    const t = store.addTask('New task', store.me?.id);
    app.selectTask(t.id);
  };

  return html`
    <div class="page">
      <div class="page-head">
        <h1>${title}</h1>
        <div class="grow"></div>
        <input class="search" type="search" placeholder="Search tasks or people" value=${query} onInput=${(e) => setQuery(e.target.value)} />
        ${canAdd && html`<button onClick=${addTask} title="Add a task owned by you">＋ New Task</button>`}
      </div>
      <div class="filterbar">
        <${Dropdown} label=${`Priority${priorities.size ? `: ${[...priorities].map((p) => p[0].toUpperCase() + p.slice(1)).join(', ')}` : ''} ▾`} active=${priorities.size}>
          ${PRIORITIES.map((p) => html`<label class="menu-check"><input type="checkbox" checked=${priorities.has(p.id)} onChange=${() => togglePriority(p.id)} /> ${p.label}</label>`)}
        <//>
        <${Dropdown} label=${`Created${created !== 'any' ? `: ${CREATED.find((c) => c.id === created).label}` : ''} ▾`} active=${created !== 'any'}>
          ${CREATED.map((c) => html`<button class=${cx('menu-item', created === c.id && 'checked')} onClick=${(e) => { setCreated(c.id); e.target.closest('details').open = false; }}>${c.label}</button>`)}
        <//>
        <${Dropdown} label=${`Time${duration !== 'any' ? `: ${DURATION.find((c) => c.id === duration).label}` : ''} ▾`} active=${duration !== 'any'}>
          ${DURATION.map((c) => html`<button class=${cx('menu-item', duration === c.id && 'checked')} onClick=${(e) => { setDuration(c.id); e.target.closest('details').open = false; }}>${c.label}</button>`)}
        <//>
        <${Dropdown} label=${`Sort: ${SORTS.find((s) => s.id === sort)?.short ?? 'Default'} ▾`} active=${sort !== 'standard'}>
          ${SORTS.map((s) => html`<button class=${cx('menu-item', sort === s.id && 'checked')} onClick=${(e) => { setSort(s.id); e.target.closest('details').open = false; }}>${s.label}</button>`)}
        <//>
        ${filtering && html`<button class="link" onClick=${clear}>Clear</button>`}
        <div class="grow"></div>
        <span class="muted small">${filtering ? `${shownCount} of ${total}` : `${total} task${total === 1 ? '' : 's'}`}</span>
      </div>
      <div class="list">
        ${total === 0 && html`<${Empty} title=${emptyTitle} message=${emptyMessage} />`}
        ${total > 0 && shownCount === 0 && html`<${Empty} icon="🔎" title="No matching tasks" message="Try other words or filters."><button onClick=${clear}>Clear Filters</button><//>`}
        ${shown.map((s) => html`
          <section key=${s.id}>
            ${s.title && html`<div class="section-head"><span>${s.title}</span><span class="muted small">${s.tasks.length}</span>
              ${personSections && store.person(s.id) && html`<button class="link small" onClick=${() => app.openEmail(s.id)}>✉ Email tasks…</button>`}</div>`}
            ${s.tasks.map((t) => html`<${TaskRow} key=${t.id} task=${t} />`)}
          </section>`)}
      </div>
    </div>`;
}

export function TaskRow({ task: t }) {
  const app = useApp();
  const { store, timer } = app;
  const blockers = store.openBlockers(t);
  const waiting = store.openDependents(t).filter((d) => !store.isMine(d));
  const active = timer.isActive(t.id);
  const selected = app.selectedTaskId === t.id;
  return html`
    <div class=${cx('row', selected && 'selected', !isOpen(t.status) && 'closed')} onClick=${() => app.selectTask(t.id)}
      onKeyDown=${(e) => { if (e.key === 'Delete' || e.key === 'Backspace') app.confirm(moveToDeletedPrompt(t, () => store.deleteTask(t.id))); }} tabIndex="0">
      <button class=${cx('check', `st-${t.status}`)} title=${t.status === 'done' ? 'Mark not done' : 'Mark done'}
        onClick=${(e) => { e.stopPropagation(); store.toggleDone(t.id); }}>${t.status === 'done' ? '✓' : t.status === 'cancelled' ? '✕' : t.status === 'in_progress' ? '◐' : ''}</button>
      <div class="row-main">
        <div class="row-title"><span class="key">${taskKey(t)}</span> ${t.title}</div>
        <div class="row-meta">
          <span>${store.ownerName(t)}</span>
          ${t.dueDate && html`<span class=${cx(isOverdue(t) && 'overdue')}>📅 ${friendly(t.dueDate)}</span>`}
          ${blockers.length > 0 && html`<span class="warn">⏳ waiting on ${blockers.map(taskKey).join(', ')}</span>`}
          ${waiting.length > 0 && html`<span class="alert">🙋 ${waiting.length} waiting on this</span>`}
        </div>
      </div>
      ${active ? html`<span class="badge timer-badge">⏱ ${clockText(timer.remaining)}${timer.isPaused ? ' ⏸' : ''}</span>`
        : t.estimateMinutes != null && html`<span class="badge">~${minutesText(t.estimateMinutes)}</span>`}
      ${t.priority !== 'medium' && html`<${PriorityBadge} p=${t.priority} />`}
      <div class="row-actions">
        ${isOpen(t.status) && !active && html`<button class="icon-btn" title="Start timer" onClick=${(e) => { e.stopPropagation(); timer.start(t.id, t.estimateMinutes ?? 25); }}>▶</button>`}
        <button class="icon-btn" title="Delete…" onClick=${(e) => { e.stopPropagation(); app.confirm(moveToDeletedPrompt(t, () => store.deleteTask(t.id))); }}>🗑</button>
      </div>
    </div>`;
}

// ---------------------------------------------------------------- Timer

export function TimerControls({ task: t, compact = false }) {
  const { timer } = useApp();
  if (!timer.isActive(t.id)) {
    return html`<button class="primary" onClick=${() => timer.start(t.id, t.estimateMinutes ?? 25)}>▶ Start ${t.estimateMinutes ? minutesText(t.estimateMinutes) : '25m'} timer</button>`;
  }
  return html`
    <div class=${cx('timer-controls', compact && 'compact')}>
      <span class="timer-clock">${clockText(timer.remaining)}</span>
      <div class="progress"><div style=${{ width: `${timer.progress * 100}%` }}></div></div>
      ${timer.isRunning ? html`<button onClick=${() => timer.pause()}>⏸ Pause</button>` : html`<button onClick=${() => timer.resume()}>▶ Resume</button>`}
      <button onClick=${() => timer.add(5)}>+5 min</button>
      <button onClick=${() => timer.stop()} title="Stop and log the time so far">⏹ Stop</button>
    </div>`;
}

export function TimerBanner() {
  const app = useApp();
  const { timer, store } = app;
  if (!timer.session) return null;
  const t = store.task(timer.session.taskId);
  if (!t) return null;
  return html`
    <div class="timer-banner" onClick=${() => app.selectTask(t.id)} title="Open task">
      <div class="small muted">${timer.isPaused ? 'Paused' : 'Focusing on'} ${taskKey(t)}</div>
      <div class="timer-banner-title">${t.title}</div>
      <div class="timer-banner-row">
        <span class="timer-clock">${clockText(timer.remaining)}</span>
        <div class="grow"></div>
        ${timer.isRunning ? html`<button class="icon-btn" title="Pause" onClick=${(e) => { e.stopPropagation(); timer.pause(); }}>⏸</button>`
          : html`<button class="icon-btn" title="Resume" onClick=${(e) => { e.stopPropagation(); timer.resume(); }}>▶</button>`}
        <button class="icon-btn" title="Stop and log time" onClick=${(e) => { e.stopPropagation(); timer.stop(); }}>⏹</button>
      </div>
      <div class="progress"><div style=${{ width: `${timer.progress * 100}%` }}></div></div>
    </div>`;
}

// ---------------------------------------------------------------- Detail

function EstimateInfoView({ task: t }) {
  const info = t.estimateInfo;
  if (!info) return null;
  const changed = t.estimateMinutes != null && t.estimateMinutes !== info.minutes;
  const from = info.source === 'meeting_agent' ? `while processing “${info.meetingTitle ?? 'meeting notes'}”` : 'from the ✨ button';
  return html`
    <div class="estimate-info">
      <div><b>Gemini suggested ~${minutesText(info.minutes)}</b>${info.reason && html` — ${info.reason}`}</div>
      ${changed && html`<div class="muted small">You changed it to ${minutesText(t.estimateMinutes)}.</div>`}
      ${info.thoughts && html`<details><summary class="small">Gemini's reasoning</summary><pre class="thoughts">${info.thoughts}</pre></details>`}
      <div class="muted small">${info.model} · ${from} · ${dateTime(info.date)}</div>
    </div>`;
}

export function TaskDetail({ taskId }) {
  const app = useApp();
  const { store } = app;
  const t = store.task(taskId);
  const [estimating, setEstimating] = useState(false);
  const [estimateError, setEstimateError] = useState('');
  const [note, setNote] = useState('');
  const [addOwner, setAddOwner] = useState('');
  const [addBlocker, setAddBlocker] = useState('');
  useEffect(() => { setEstimateError(''); setNote(''); }, [taskId]);
  if (!t) return html`<div class="detail"><${Empty} icon="👈" title="No task selected" /></div>`;

  const update = (fn) => store.updateTask(t.id, fn);
  const blockers = t.blockedBy.map((id) => store.task(id)).filter(Boolean);
  const dependents = store.tasks.filter((x) => x.blockedBy.includes(t.id));
  const meetings = t.meetingIds.map((id) => store.data.meetings.find((m) => m.id === id)).filter(Boolean);
  const otherPeople = store.people.filter((p) => !t.owners.some((o) => o.personId === p.id));
  const blockerChoices = store.allOpen.filter((x) => x.id !== t.id && !t.blockedBy.includes(x.id));

  const suggest = async () => {
    setEstimating(true); setEstimateError('');
    try {
      const gemini = await app.gemini();
      const info = await suggestEstimate(t, store.ownersDetail(t), gemini);
      update((x) => { x.estimateMinutes = info.minutes; x.estimateInfo = info; });
    } catch (e) { setEstimateError(e.message); }
    setEstimating(false);
  };
  const setEstimate = (m) => update((x) => { if (m == null) delete x.estimateMinutes; else x.estimateMinutes = m; });

  return html`
    <div class="detail" key=${t.id}>
      <div class="detail-head">
        <span class="key big">${taskKey(t)}</span>
        <div class="grow"></div>
        <button class="icon-btn" title="Close" onClick=${() => app.selectTask(null)}>✕</button>
      </div>
      <textarea class="title-input" rows="2" value=${t.title} onChange=${(e) => update((x) => { x.title = e.target.value.trim() || x.title; })}></textarea>

      <div class="field-grid">
        <label>Status</label>
        <select value=${t.status} onChange=${(e) => update((x) => { x.status = e.target.value; })}>
          ${STATUSES.map((s) => html`<option value=${s.id}>${s.label}</option>`)}
        </select>
        <label>Priority</label>
        <select value=${t.priority} onChange=${(e) => update((x) => { x.priority = e.target.value; })}>
          ${PRIORITIES.map((p) => html`<option value=${p.id}>${p.label}</option>`)}
        </select>
        <label>Due</label>
        <div class="hstack">
          <input type="date" value=${t.dueDate ? ymd(t.dueDate) : ''} onChange=${(e) => update((x) => { const d = parseYmd(e.target.value); if (d) x.dueDate = iso(d); else delete x.dueDate; })} />
          ${t.dueDate && html`<button class="link small" onClick=${() => update((x) => { delete x.dueDate; })}>Clear</button>`}
          ${isOverdue(t) && html`<span class="overdue small">Overdue</span>`}
        </div>
      </div>

      <h3>⏱ Time</h3>
      <div class="card">
        <div class="hstack wrap">
          <label class="small">Suggested time</label>
          <input type="number" min="5" max="2400" step="5" class="num" placeholder="min" value=${t.estimateMinutes ?? ''}
            onChange=${(e) => { const v = parseInt(e.target.value, 10); setEstimate(Number.isFinite(v) && v > 0 ? Math.min(2400, v) : null); }} />
          <span class="muted small">min</span>
          ${[15, 30, 60, 120].map((m) => html`<button class=${cx('chip', t.estimateMinutes === m && 'on')} onClick=${() => setEstimate(m)}>${minutesText(m)}</button>`)}
          <button onClick=${suggest} disabled=${estimating} title="Ask Gemini for an estimate">${estimating ? 'Asking Gemini…' : '✨ Suggest'}</button>
        </div>
        ${estimateError && html`<div class="error small">${estimateError}</div>`}
        <${EstimateInfoView} task=${t} />
        ${isOpen(t.status) && html`<div class="hstack wrap mt"><${TimerControls} task=${t} />
          ${app.timer.isActive(t.id) && html`<button onClick=${() => { app.timer.stop(); store.toggleDone(t.id); }}>✓ Done</button>`}</div>`}
        <div class="muted small mt">Time spent: ${t.timeSpent > 0 ? spentText(t.timeSpent) : 'none yet'}</div>
      </div>

      <h3>👥 Owners</h3>
      <div class="card">
        ${t.owners.length === 0 && html`<div class="muted small">Unassigned</div>`}
        ${t.owners.map((o) => html`
          <div class="owner-row" key=${o.id}>
            <span class="grow">${store.person(o.personId)?.name ?? '?'}</span>
            <input class="num" type="number" min="0" max="100" placeholder="%" title="Share of the work" value=${o.share ?? ''}
              onChange=${(e) => update((x) => { const w = x.owners.find((y) => y.id === o.id); const v = parseInt(e.target.value, 10); if (Number.isFinite(v)) w.share = Math.max(0, Math.min(100, v)); else delete w.share; })} />
            <input placeholder="Responsibility" value=${o.responsibility}
              onChange=${(e) => update((x) => { x.owners.find((y) => y.id === o.id).responsibility = e.target.value.trim(); })} />
            <button class="icon-btn" title="Remove owner" onClick=${() => update((x) => { x.owners = x.owners.filter((y) => y.id !== o.id); })}>✕</button>
          </div>`)}
        ${otherPeople.length > 0 && html`
          <div class="hstack mt">
            <select value=${addOwner} onChange=${(e) => setAddOwner(e.target.value)}>
              <option value="">Add owner…</option>
              ${otherPeople.map((p) => html`<option value=${p.id}>${p.name}${p.isMe ? ' (me)' : ''}</option>`)}
            </select>
            <button disabled=${!addOwner} onClick=${() => { update((x) => { x.owners.push({ id: uuid(), personId: addOwner, responsibility: '' }); }); setAddOwner(''); }}>Add</button>
          </div>`}
      </div>

      <h3>📝 Details</h3>
      <textarea class="details-input" rows="4" placeholder="What exactly needs doing, links, acceptance criteria…" value=${t.details}
        onChange=${(e) => update((x) => { x.details = e.target.value; })}></textarea>

      <h3>🔗 Dependencies</h3>
      <div class="card">
        <div class="small muted">Waiting on</div>
        ${blockers.length === 0 && html`<div class="small">Nothing</div>`}
        ${blockers.map((b) => html`
          <div class="dep-row"><button class="link" onClick=${() => app.selectTask(b.id)}>${taskKey(b)} ${b.title}</button>
            <span class="muted small">${store.ownerName(b)} · ${isOpen(b.status) ? 'open' : b.status}</span>
            <button class="icon-btn" title="Remove" onClick=${() => update((x) => { x.blockedBy = x.blockedBy.filter((id) => id !== b.id); x.notes.push({ id: uuid(), date: iso(), text: `No longer blocked by ${taskKey(b)}` }); })}>✕</button></div>`)}
        <div class="hstack mt">
          <select value=${addBlocker} onChange=${(e) => setAddBlocker(e.target.value)}>
            <option value="">Add a task this waits on…</option>
            ${blockerChoices.map((x) => html`<option value=${x.id}>${taskKey(x)} ${x.title.slice(0, 60)} (${store.ownerName(x)})</option>`)}
          </select>
          <button disabled=${!addBlocker} onClick=${() => { const b = store.task(addBlocker); update((x) => { x.blockedBy.push(addBlocker); x.notes.push({ id: uuid(), date: iso(), text: `Now blocked by ${taskKey(b)}` }); }); setAddBlocker(''); }}>Add</button>
        </div>
        ${dependents.length > 0 && html`<div class="small muted mt">Waiting on this</div>
          ${dependents.map((d) => html`<div class="dep-row"><button class="link" onClick=${() => app.selectTask(d.id)}>${taskKey(d)} ${d.title}</button><span class="muted small">${store.ownerName(d)}</span></div>`)}`}
      </div>

      ${meetings.length > 0 && html`<h3>💬 From meetings</h3>
        <div class="card">${meetings.map((m) => html`<div><button class="link" onClick=${() => app.openMeeting(m.id)}>${m.title}</button> <span class="muted small">${shortDate(m.date)}</span></div>`)}</div>`}

      <h3>🕑 History</h3>
      <div class="card">
        <div class="hstack">
          <input class="grow" placeholder="Add a note…" value=${note} onInput=${(e) => setNote(e.target.value)}
            onKeyDown=${(e) => { if (e.key === 'Enter' && note.trim()) { update((x) => { x.notes.push({ id: uuid(), date: iso(), text: note.trim() }); }); setNote(''); } }} />
          <button disabled=${!note.trim()} onClick=${() => { update((x) => { x.notes.push({ id: uuid(), date: iso(), text: note.trim() }); }); setNote(''); }}>Add</button>
        </div>
        ${[...t.notes].reverse().map((n) => html`<div class="note" key=${n.id}><span class="muted small">${dateTime(n.date)}</span><div>${n.text}</div></div>`)}
        <div class="muted small mt">Created ${dateTime(t.createdAt)} · Updated ${dateTime(t.updatedAt)}</div>
      </div>

      <div class="hstack mt">
        <button onClick=${() => app.openEmail(t.owners.find((o) => o.personId !== store.me?.id)?.personId ?? t.owners[0]?.personId, [t.id])} disabled=${!t.owners.length}>✉ Email…</button>
        <div class="grow"></div>
        <button class="danger" onClick=${() => app.confirm(moveToDeletedPrompt(t, () => { store.deleteTask(t.id); app.selectTask(null); }))}>🗑 Delete…</button>
      </div>
    </div>`;
}

export { Store };
