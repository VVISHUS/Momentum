// App shell: loads data, wires store + timer + planner, sidebar navigation and modals.
import { html, render, useState, useEffect, AppCtx, cx, DoubleConfirm, Modal, chime, notify } from './ui/core.js';
import { TaskBoard, TaskDetail, TimerBanner } from './ui/tasks.js';
import { PlanView, scheduleReminders } from './ui/plan.js';
import { MeetingsView, PeopleView, DeletedView, SettingsModal, EmailModal, IngestModal } from './ui/panels.js';
import { Store, addDays, taskKey, spentText, isOpen } from './model.js';
import * as P from './planner.js';

const api = window.momentum;

const prefs = {
  get(k, f) { try { const v = localStorage.getItem(`pref.${k}`); return v == null ? f : JSON.parse(v); } catch { return f; } },
  set(k, v) { try { localStorage.setItem(`pref.${k}`, JSON.stringify(v)); } catch { /* ignore */ } },
};

const NAV = [
  { group: null, items: [
    { id: 'plan', icon: '🗓', title: 'Plan My Day' },
    { id: 'focus', icon: '🎯', title: 'Focus' },
    { id: 'mine', icon: '👤', title: 'My Tasks' },
    { id: 'waitingOnYou', icon: '⏳', title: 'Waiting on You', alert: true },
    { id: 'waitingOnOthers', icon: '⌛', title: "You're Waiting On" },
  ] },
  { group: 'Tracker', items: [
    { id: 'team', icon: '👥', title: "Others' Tasks" },
    { id: 'allOpen', icon: '📥', title: 'All Open' },
    { id: 'closed', icon: '✅', title: 'Done & Cancelled' },
    { id: 'deleted', icon: '🗑', title: 'Recently Deleted' },
  ] },
  { group: 'Sources', items: [
    { id: 'meetings', icon: '💬', title: 'Meetings' },
    { id: 'people', icon: '🧑‍🤝‍🧑', title: 'People' },
  ] },
];

function counts(store) {
  return {
    mine: store.myOpen.length,
    waitingOnYou: store.blockingOthers.length,
    waitingOnOthers: store.waitingOnOthers.length,
    team: store.othersOpen.length,
    allOpen: store.allOpen.length,
    deleted: store.data.deletedTasks.length || null,
    meetings: store.data.meetings.length,
    people: store.people.length,
  };
}

function focusSections(store) {
  const seen = new Set();
  const take = (ts) => ts.filter((t) => !seen.has(t.id) && seen.add(t.id));
  const weekAhead = addDays(new Date(), 7);
  return [
    { id: 'blocking', title: 'People are waiting on you', tasks: take(store.blockingOthers) },
    { id: 'due', title: 'Overdue & due this week', tasks: take(store.myOpen.filter((t) => t.dueDate && new Date(t.dueDate) <= weekAhead)) },
    { id: 'progress', title: 'In progress', tasks: take(store.myOpen.filter((t) => t.status === 'in_progress')) },
    { id: 'waiting', title: 'Waiting on others', tasks: take(store.waitingOnOthers) },
    { id: 'rest', title: 'Up next', tasks: take(store.myOpen) },
  ];
}

function teamSections(store) {
  const meId = store.me?.id;
  const groups = new Map();
  for (const t of store.othersOpen) {
    const key = t.owners.map((o) => o.personId).find((id) => id !== meId) ?? 'unassigned';
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(t);
  }
  return [...groups.entries()].map(([id, tasks]) => ({ id, title: store.person(id)?.name ?? 'Unassigned', tasks }))
    .sort((a, b) => a.title.localeCompare(b.title));
}

function App({ store, timer, dataPath, warning }) {
  const [, setVersion] = useState(0);
  const [selection, setSelection] = useState(() => prefs.get('sidebar', 'plan'));
  const [selectedTaskId, setSelectedTaskId] = useState(null);
  const [selectedMeetingId, setSelectedMeetingId] = useState(null);
  const [modal, setModal] = useState(null); // 'ingest' | 'settings' | { email } | null
  const [prompt, setPrompt] = useState(null);
  const [toastText, setToastText] = useState(warning ?? '');

  useEffect(() => {
    const bump = () => setVersion((v) => v + 1);
    const a = store.subscribe(bump), b = timer.subscribe(bump);
    // New day: build today's plan, carrying unfinished tasks into the morning.
    P.ensureTodayPlan(store);
    const dayCheck = setInterval(() => P.ensureTodayPlan(store), 60000);
    const onFocus = () => P.ensureTodayPlan(store);
    window.addEventListener('focus', onFocus);
    api.onMenu((what) => {
      if (what === 'process') setModal('ingest');
      if (what === 'settings') setModal('settings');
      if (what === 'replan') P.replan(store, P.todayId());
    });
    return () => { a(); b(); clearInterval(dayCheck); window.removeEventListener('focus', onFocus); };
  }, []);
  useEffect(() => { if (toastText) { const t = setTimeout(() => setToastText(''), 6000); return () => clearTimeout(t); } }, [toastText]);

  const ctx = {
    store, timer, dataPath, selectedTaskId, selectedMeetingId,
    selectTask: (id) => setSelectedTaskId(id),
    openMeeting: (id) => { setSelectedMeetingId(id); setSelection('meetings'); },
    openEmail: (personId, taskIds = []) => personId && setModal({ email: { personId, taskIds } }),
    confirm: (p) => setPrompt(p),
    toast: (t) => setToastText(t),
    onUsage: (fn) => { App.usage.add(fn); return () => App.usage.delete(fn); },
    /** A Gemini client for the chosen (or auto-picked) model. */
    gemini: async () => {
      if (!(await api.hasKey())) { setModal('settings'); throw new Error('Add your Gemini API key in Settings first.'); }
      const model = await api.resolveModel(prefs.get('geminiModel', ''));
      return { model, generate: (body, feature) => api.generate(body, feature, model) };
    },
  };

  const go = (id) => { setSelection(id); prefs.set('sidebar', id); };
  const c = counts(store);

  let main;
  switch (selection) {
    case 'plan': main = html`<${PlanView} />`; break;
    case 'focus': main = html`<${TaskBoard} title="Focus" sections=${focusSections(store)} emptyTitle="Nothing on your plate" emptyMessage="Process some meeting notes to fill your tracker." />`; break;
    case 'mine': main = html`<${TaskBoard} title="My Tasks" sections=${[{ id: 'mine', title: null, tasks: store.myOpen }]} emptyTitle="No open tasks" emptyMessage="Tasks owned by you show up here." />`; break;
    case 'waitingOnYou': main = html`<${TaskBoard} title="Waiting on You" sections=${[{ id: 'wy', title: 'Someone is blocked until you finish these', tasks: store.blockingOthers }]} emptyTitle="Nobody is waiting on you" emptyMessage="Nice." />`; break;
    case 'waitingOnOthers': main = html`<${TaskBoard} title="You're Waiting On" sections=${[{ id: 'wo', title: 'Your tasks that are blocked by someone else', tasks: store.waitingOnOthers }]} emptyTitle="You're not blocked" emptyMessage="None of your tasks are waiting on others." />`; break;
    case 'team': main = html`<${TaskBoard} title="Others' Tasks" sections=${teamSections(store)} personSections=${true} canAdd=${false} emptyTitle="No tasks for others" emptyMessage="Tasks owned by teammates show up here." />`; break;
    case 'allOpen': main = html`<${TaskBoard} title="All Open" sections=${[{ id: 'all', title: null, tasks: store.allOpen }]} emptyTitle="No open tasks" />`; break;
    case 'closed': main = html`<${TaskBoard} title="Done & Cancelled" sections=${[{ id: 'closed', title: null, tasks: store.closed }]} canAdd=${false} emptyTitle="Nothing closed yet" />`; break;
    case 'deleted': main = html`<${DeletedView} />`; break;
    case 'meetings': main = html`<${MeetingsView} />`; break;
    case 'people': main = html`<${PeopleView} />`; break;
    default: main = html`<${PlanView} />`;
  }

  const finished = timer.finished;
  const finishedTask = finished && store.task(finished.taskId);

  return html`
    <${AppCtx.Provider} value=${ctx}>
      <div class="app">
        <nav class="sidebar">
          <div class="brand">Momentum</div>
          <div class="nav">
            ${NAV.map((g) => html`
              ${g.group && html`<div class="nav-group">${g.group}</div>`}
              ${g.items.map((it) => html`
                <button class=${cx('nav-item', selection === it.id && 'active')} onClick=${() => go(it.id)}>
                  <span class="nav-icon">${it.icon}</span><span class="grow">${it.title}</span>
                  ${c[it.id] != null && html`<span class=${cx('count', it.alert && c[it.id] > 0 && 'alert')}>${c[it.id]}</span>`}
                </button>`)}`)}
          </div>
          <div class="sidebar-bottom">
            <${TimerBanner} />
            <button class="primary process" onClick=${() => setModal('ingest')} title="Turn meeting notes, transcripts or images into tasks (Ctrl+Shift+N)">🪄 Process Meeting Notes</button>
            <button class="settings-row" onClick=${() => setModal('settings')} title="Gemini key, model, usage and quota (Ctrl+,)">⚙️ Settings</button>
          </div>
        </nav>
        <main class="main">${main}</main>
        ${selectedTaskId && store.task(selectedTaskId) && html`<aside class="inspector"><${TaskDetail} taskId=${selectedTaskId} /></aside>`}
      </div>
      ${modal === 'ingest' && html`<${IngestModal} onClose=${() => setModal(null)} />`}
      ${modal === 'settings' && html`<${SettingsModal} onClose=${() => setModal(null)} />`}
      ${modal?.email && html`<${EmailModal} personId=${modal.email.personId} taskIds=${modal.email.taskIds} onClose=${() => setModal(null)} />`}
      ${prompt && html`<${DoubleConfirm} prompt=${prompt} onDone=${setPrompt} />`}
      ${finishedTask && html`
        <${Modal} title="Time's up" icon="⏰" width=${460} onClose=${() => timer.dismissFinished()} footer=${html`
          ${isOpen(finishedTask.status) && html`<button class="primary" onClick=${() => { store.toggleDone(finishedTask.id); timer.dismissFinished(); }}>Mark Done</button>`}
          <button onClick=${() => timer.start(finishedTask.id, 15)}>Another 15 min</button>
          <div class="grow"></div>
          <button onClick=${() => timer.dismissFinished()}>OK</button>`}>
          <p>You spent ${spentText(finished.seconds)} on ${taskKey(finishedTask)} “${finishedTask.title}”. Total so far: ${spentText(finishedTask.timeSpent)}.</p>
        <//>`}
      ${toastText && html`<div class="toast" onClick=${() => setToastText('')}>${toastText}</div>`}
    <//>`;
}
App.usage = new Set();

async function main() {
  const loaded = await api.loadData();
  let queue = Promise.resolve();
  const persist = (json) => { queue = queue.then(() => api.saveData(json)).catch((e) => console.error('Save failed', e)); };
  const store = new Store(loaded.raw, { persist, prefs, meName: loaded.userName });
  if (loaded.imported) store.save();
  const { FocusTimer } = await import('./timer.js');
  const timer = new FocusTimer(store, {
    onFinish: (f) => {
      const t = store.task(f.taskId);
      notify("Time's up", `${spentText(f.seconds)} on ${t ? `${taskKey(t)} · ${t.title}` : 'task'}`);
      chime();
      api.requestAttention();
    },
  });
  P.hooks.onPlanSaved = (p) => scheduleReminders(store, p, notify);
  api.onUsageChanged(() => App.usage.forEach((fn) => fn()));
  render(html`<${App} store=${store} timer=${timer} dataPath=${loaded.path} warning=${loaded.warning} />`, document.getElementById('root'));
  const today = P.getPlan(store, P.todayId());
  if (today) scheduleReminders(store, today, notify);
}

main().catch((e) => {
  document.getElementById('root').innerHTML = `<div class="fatal"><h2>Momentum couldn't start</h2><pre></pre></div>`;
  document.querySelector('.fatal pre').textContent = e.stack || String(e);
});
