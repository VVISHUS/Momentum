// Plan My Day: timeline of today's blocks with actions. Scheduling itself lives in planner.js.
import { html, useState, useEffect, useApp, cx, Modal, Dropdown, Empty } from './core.js';
import { TimerControls } from './tasks.js';
import { taskKey, clock, minutesText, isOpen, friendly, uuid, weekdayYmd } from '../model.js';
import * as P from '../planner.js';
import { suggestEstimate } from '../agent.js';

const toHHMM = (m) => `${String(Math.floor(m / 60)).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`;
const fromHHMM = (s) => { const [h, m] = String(s).split(':').map(Number); return Number.isFinite(h) && Number.isFinite(m) ? h * 60 + m : null; };

export function PlanView() {
  const app = useApp();
  const { store } = app;
  const [, setTick] = useState(0);
  const [editMeeting, setEditMeeting] = useState(null);
  const [estimating, setEstimating] = useState('');
  useEffect(() => { const i = setInterval(() => setTick((x) => x + 1), 30000); return () => clearInterval(i); }, []);

  const id = P.todayId();
  const p = P.getPlan(store, id); // created by the app on launch, on focus and after midnight
  if (!p) return html`<div class="page"><${Empty} title="No plan yet" /></div>`;

  const now = new Date();
  const nowMin = P.minutesNow(p, now);
  const taskBlocks = p.blocks.filter((b) => b.kind === 'task');
  const plannedMin = taskBlocks.filter((b) => b.end > nowMin).reduce((n, b) => n + Math.min(b.end - b.start, b.end - Math.max(nowMin, b.start)), 0);
  const freeMin = p.blocks.filter((b) => b.kind === 'free' && b.end > nowMin).reduce((n, b) => n + (b.end - Math.max(b.start, nowMin)), 0);
  const meetingMin = p.meetings.reduce((n, m) => n + (m.end - m.start), 0);
  const plannedIds = new Set(taskBlocks.map((b) => b.taskId));
  const doneCount = [...plannedIds].filter((tid) => store.task(tid)?.status === 'done').length;
  const missed = P.missedBlocks(store, p, now);
  const unplanned = P.unplannedCount(store, p);
  const noEstimate = P.planCandidates(store, p).filter((t) => t.estimateMinutes == null);
  const waiting = P.waitingTasks(store);
  const dayOver = nowMin >= p.dayEnd;

  const replan = () => P.replan(store, id);
  const reminders = P.PlanDefaults.notify(store);

  const estimateAll = async () => {
    try {
      const gemini = await app.gemini();
      for (const [i, t] of noEstimate.entries()) {
        setEstimating(`Estimating ${i + 1} of ${noEstimate.length}…`);
        const info = await suggestEstimate(t, store.ownersDetail(t), gemini);
        store.updateTask(t.id, (x) => { x.estimateMinutes = info.minutes; x.estimateInfo = info; });
      }
      setEstimating('');
      replan();
    } catch (e) { setEstimating(''); app.toast(e.message); }
  };

  return html`
    <div class="page">
      <div class="page-head">
        <div><h1>Plan My Day</h1><div class="muted small">${weekdayYmd(now)} · ${clock(p.dayStart)} – ${clock(p.dayEnd)} · planned ${new Date(p.plannedAt).toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })}</div></div>
        <div class="grow"></div>
        <button onClick=${() => setEditMeeting({ id: uuid(), title: '', start: Math.max(p.dayStart, Math.ceil(nowMin / 15) * 15), end: Math.max(p.dayStart, Math.ceil(nowMin / 15) * 15) + 30, isNew: true })}>＋ Add Meeting</button>
        <${HoursEditor} plan=${p} />
        <button onClick=${replan} title="Re-plan from now (Ctrl+R)">↻ Re-plan</button>
        <button class=${cx(reminders && 'on')} title="Reminders for each block while Momentum is open"
          onClick=${() => { store.prefs.set('planNotifications', !reminders); replan(); }}>${reminders ? '🔔 Reminders on' : '🔕 Reminders off'}</button>
      </div>

      <div class="stats">
        <div class="stat"><b>${minutesText(plannedMin)}</b><span>of work left</span></div>
        <div class="stat"><b>${doneCount}/${plannedIds.size}</b><span>tasks done</span></div>
        <div class="stat"><b>${minutesText(meetingMin)}</b><span>in meetings</span></div>
        <div class="stat"><b>${minutesText(freeMin)}</b><span>free</span></div>
        <div class="stat"><b>${p.overflow.length}</b><span>don't fit</span></div>
      </div>

      <div class="list">
        ${dayOver && html`<div class="banner info">🌙 Your day is over. Unfinished tasks move to tomorrow morning.</div>`}
        ${!dayOver && missed.length > 0 && html`<div class="banner warn">⏰ ${missed.length} block${missed.length === 1 ? '' : 's'} passed without the task being finished: ${missed.map((b) => taskKey(store.task(b.taskId))).join(', ')}.
          <button onClick=${replan}>Re-plan from Now</button></div>`}
        ${unplanned > 0 && html`<div class="banner info">🆕 ${unplanned} new task${unplanned === 1 ? '' : 's'} not in the plan yet. <button onClick=${replan}>Re-plan</button></div>`}
        ${noEstimate.length > 0 && html`<div class="banner info">⏱ ${noEstimate.length} task${noEstimate.length === 1 ? ' has' : 's have'} no suggested time, so ${P.PlanDefaults.fallbackMinutes} min is assumed.
          <button disabled=${!!estimating} onClick=${estimateAll}>${estimating || '✨ Estimate with Gemini'}</button></div>`}

        <div class="timeline">
          ${p.blocks.map((b) => html`<${Block} key=${b.id} block=${b} plan=${p} nowMin=${nowMin} onEditMeeting=${setEditMeeting} />`)}
        </div>

        ${p.overflow.length > 0 && html`
          <h3>Doesn't fit today <span class="muted small">— planned first thing tomorrow if still open</span></h3>
          <div class="card">${p.overflow.map((tid) => { const t = store.task(tid); return t && html`
            <div class="dep-row"><button class="link" onClick=${() => app.selectTask(t.id)}>${taskKey(t)} ${t.title}</button>
              <span class="muted small">~${minutesText(P.remainingMinutes(t, p.credited[t.id] ?? 0))}</span>
              <button class="small" onClick=${() => P.movePlanTask(store, t.id, true, id)}>Move Earlier</button></div>`; })}</div>`}

        ${p.skipped.length > 0 && html`
          <h3>Not today</h3>
          <div class="card">${p.skipped.map((tid) => { const t = store.task(tid); return t && html`
            <div class="dep-row"><span>${taskKey(t)} ${t.title}</span>
              <button class="small" onClick=${() => P.updatePlan(store, id, (x) => { x.skipped = x.skipped.filter((s) => s !== tid); })}>Add Back</button></div>`; })}</div>`}

        ${waiting.length > 0 && html`
          <h3>Blocked — waiting on others</h3>
          <div class="card">${waiting.map((t) => html`
            <div class="dep-row"><button class="link" onClick=${() => app.selectTask(t.id)}>${taskKey(t)} ${t.title}</button>
              <span class="muted small">waits on ${store.openBlockers(t).map((b) => `${taskKey(b)} (${store.ownerName(b)})`).join(', ')}</span></div>`)}</div>`}
      </div>
      ${editMeeting && html`<${MeetingEditor} meeting=${editMeeting} plan=${p} onClose=${() => setEditMeeting(null)} />`}
    </div>`;
}

function Block({ block: b, plan: p, nowMin, onEditMeeting }) {
  const app = useApp();
  const { store, timer } = app;
  const past = b.end <= nowMin, current = b.start <= nowMin && nowMin < b.end;
  const time = html`<div class="block-time"><b>${clock(b.start)}</b><span>${clock(b.end)}</span><span class="muted">${minutesText(b.end - b.start)}</span></div>`;

  if (b.kind === 'task') {
    const t = store.task(b.taskId);
    if (!t) return null;
    const done = !isOpen(t.status);
    return html`
      <div class=${cx('block', 'task', past && 'past', current && 'current', done && 'done')}>
        ${time}
        <div class="block-body">
          <div class="block-title">
            <button class=${cx('check', `st-${t.status}`)} onClick=${() => { store.toggleDone(t.id); if (!done) P.replan(store, p.id); }} title=${done ? 'Mark not done' : 'Done (and re-plan)'}>${done ? '✓' : ''}</button>
            <span class="key">${taskKey(t)}</span> ${t.title}
            ${b.parts && html`<span class="badge">Part ${b.part} of ${b.parts}</span>`}
            ${b.carriedOver && html`<span class="badge warn">From yesterday</span>`}
            ${current && html`<span class="badge now">Now</span>`}
          </div>
          <div class="row-meta">
            ${t.dueDate && html`<span>📅 ${friendly(t.dueDate)}</span>`}
            <span>${t.estimateMinutes ? `~${minutesText(t.estimateMinutes)} suggested` : 'no suggested time'}</span>
            ${store.openDependents(t).some((d) => !store.isMine(d)) && html`<span class="alert">🙋 someone is waiting on this</span>`}
          </div>
          ${!done && !past && html`
            <div class="hstack wrap mt">
              ${timer.isActive(t.id) ? html`<${TimerControls} task=${t} compact />` : html`<button class="primary small" onClick=${() => timer.start(t.id, b.end - Math.max(b.start, nowMin))}>▶ Start ${minutesText(b.end - Math.max(b.start, nowMin))}</button>`}
              <${Dropdown} label="More ▾">
                <button class="menu-item" onClick=${() => P.movePlanTask(store, t.id, true, p.id)}>Move Earlier</button>
                <button class="menu-item" onClick=${() => P.movePlanTask(store, t.id, false, p.id)}>Move Later</button>
                <button class="menu-item" onClick=${() => app.selectTask(t.id)}>Open Details</button>
                <button class="menu-item" onClick=${() => P.updatePlan(store, p.id, (x) => { x.skipped.push(t.id); })}>Not Today</button>
              <//>
            </div>`}
        </div>
      </div>`;
  }
  if (b.kind === 'followUp') {
    return html`
      <div class=${cx('block', 'followup', past && 'past', current && 'current')}>
        ${time}
        <div class="block-body">
          <div class="block-title">🙋 Check on others' tasks</div>
          ${b.followUps.map((f) => { const person = store.person(f.personId); return html`
            <div class="followup-person">
              <div class="hstack"><b>${person?.name ?? '?'}</b><div class="grow"></div>
                <button class="link small" onClick=${() => app.openEmail(f.personId, f.items.map((i) => i.taskId))}>✉ Email</button></div>
              ${f.items.map((i) => { const t = store.task(i.taskId); return t && html`<div class="small">• <button class="link" onClick=${() => app.selectTask(t.id)}>${taskKey(t)} ${t.title}</button> <span class="muted">— ${i.reason}</span></div>`; })}
            </div>`; })}
        </div>
      </div>`;
  }
  if (b.kind === 'lunch') {
    return html`<div class=${cx('block', 'lunch', past && 'past', current && 'current')}>${time}<div class="block-body"><div class="block-title">🍽 Lunch</div></div></div>`;
  }
  if (b.kind === 'meeting') {
    const m = p.meetings.find((x) => x.id === b.meetingId);
    return html`
      <div class=${cx('block', 'meeting', past && 'past', current && 'current')}>${time}
        <div class="block-body"><div class="block-title">📅 ${b.title || 'Meeting'}
          ${m && html`<button class="link small" onClick=${() => onEditMeeting({ ...m })}>Edit</button>`}</div></div></div>`;
  }
  return html`<div class=${cx('block', 'free', past && 'past')}>${time}<div class="block-body muted">Free</div></div>`;
}

function MeetingEditor({ meeting, plan: p, onClose }) {
  const { store } = useApp();
  const [title, setTitle] = useState(meeting.title);
  const [start, setStart] = useState(toHHMM(meeting.start));
  const [end, setEnd] = useState(toHHMM(meeting.end));
  const s = fromHHMM(start), e = fromHHMM(end);
  const valid = s != null && e != null && e > s;
  const save = () => {
    P.updatePlan(store, p.id, (x) => {
      const m = { id: meeting.id, title: title.trim() || 'Meeting', start: s, end: e };
      const i = x.meetings.findIndex((y) => y.id === m.id);
      if (i >= 0) x.meetings[i] = m; else x.meetings.push(m);
    });
    onClose();
  };
  return html`
    <${Modal} title=${meeting.isNew ? 'Add Meeting' : 'Edit Meeting'} subtitle="The plan re-arranges your tasks around it." icon="📅" width=${440} onClose=${onClose}
      footer=${html`
        ${!meeting.isNew && html`<button class="danger" onClick=${() => { P.updatePlan(store, p.id, (x) => { x.meetings = x.meetings.filter((y) => y.id !== meeting.id); }); onClose(); }}>Remove</button>`}
        <div class="grow"></div>
        <button onClick=${onClose}>Cancel</button>
        <button class="primary" disabled=${!valid} onClick=${save}>${meeting.isNew ? 'Add' : 'Save'}</button>`}>
      <div class="field-grid">
        <label>Title</label><input autofocus value=${title} placeholder="e.g. Sync with Rahul" onInput=${(ev) => setTitle(ev.target.value)} />
        <label>Starts</label><input type="time" value=${start} onInput=${(ev) => setStart(ev.target.value)} />
        <label>Ends</label><input type="time" value=${end} onInput=${(ev) => setEnd(ev.target.value)} />
      </div>
      ${!valid && html`<div class="error small">The meeting must end after it starts.</div>`}
    <//>`;
}

function HoursEditor({ plan: p }) {
  const { store } = useApp();
  const [v, setV] = useState({});
  const val = (k) => v[k] ?? toHHMM(p[k]);
  const set = (k) => (e) => setV({ ...v, [k]: e.target.value });
  const apply = (asDefault) => (e) => {
    const n = { dayStart: fromHHMM(val('dayStart')), dayEnd: fromHHMM(val('dayEnd')), lunchStart: fromHHMM(val('lunchStart')), lunchEnd: fromHHMM(val('lunchEnd')) };
    if (Object.values(n).some((x) => x == null) || n.dayEnd <= n.dayStart) return;
    P.updatePlan(store, p.id, (x) => Object.assign(x, n));
    if (asDefault) P.PlanDefaults.save(store, n);
    setV({});
    e.target.closest('details').open = false;
  };
  return html`
    <${Dropdown} label="🕙 Hours & Lunch ▾" className="right">
      <div class="popover-form">
        <div class="field-grid">
          <label>Day starts</label><input type="time" value=${val('dayStart')} onInput=${set('dayStart')} />
          <label>Day ends</label><input type="time" value=${val('dayEnd')} onInput=${set('dayEnd')} />
          <label>Lunch from</label><input type="time" value=${val('lunchStart')} onInput=${set('lunchStart')} />
          <label>Lunch to</label><input type="time" value=${val('lunchEnd')} onInput=${set('lunchEnd')} />
        </div>
        <div class="hstack mt wrap">
          <button class="small" onClick=${(e) => { P.updatePlan(store, p.id, (x) => { x.lunchEnd = x.lunchStart; }); e.target.closest('details').open = false; }}>No Lunch Today</button>
          <div class="grow"></div>
          <button class="small" onClick=${apply(true)} title="Also use these hours for future days">Use as Default</button>
          <button class="primary small" onClick=${apply(false)}>Apply Today</button>
        </div>
      </div>
    <//>`;
}

// ---------------------------------------------------------------- Reminders (while the app is open)

let reminderTimers = [];
export function scheduleReminders(store, p, notify) {
  reminderTimers.forEach(clearTimeout);
  reminderTimers = [];
  if (!P.PlanDefaults.notify(store)) return;
  const day = P.planDate(p).getTime();
  const now = Date.now();
  for (const b of p.blocks) {
    let title = '', body = '', at = b.start;
    if (b.kind === 'task') {
      const t = store.task(b.taskId);
      if (!t || !isOpen(t.status)) continue;
      title = `Next up: ${taskKey(t)} · ${t.title}`;
      body = `${minutesText(b.end - b.start)} block until ${clock(b.end)}. Start the timer in Momentum.`;
    } else if (b.kind === 'followUp') {
      title = "Check on others' tasks";
      body = b.followUps.map((f) => `${store.person(f.personId)?.name ?? '?'}: ${f.items.map((i) => { const t = store.task(i.taskId); return t ? taskKey(t) : ''; }).filter(Boolean).join(', ')}`).join(' · ');
    } else if (b.kind === 'lunch') {
      title = 'Lunch break'; body = `Back at ${clock(b.end)}.`;
    } else if (b.kind === 'meeting') {
      title = `${b.title} at ${clock(b.start)}`; body = 'Starts in 5 minutes.'; at = b.start - 5;
    } else continue;
    const fire = day + at * 60000;
    if (fire <= now || fire - now > 24 * 3600000) continue;
    reminderTimers.push(setTimeout(() => notify(title, body), fire - now));
  }
}
