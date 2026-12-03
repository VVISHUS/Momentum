// Plan My Day: a deterministic, local scheduler (no AI). Port of the macOS Planner.swift.
import { Store, ymd, parseYmd, startOfDay, addDays, daysBetween, isOpen, priorityRank, iso, newPlan, newBlock, friendly } from './model.js';

/** Default working hours and lunch, in minutes after midnight (editable in Hours & Lunch). */
export const PlanDefaults = {
  fallbackMinutes: 30,
  dayStart: (s) => s.prefs.get('planDayStart', 600),
  dayEnd: (s) => s.prefs.get('planDayEnd', 1080),
  lunchStart: (s) => s.prefs.get('planLunchStart', 840),
  lunchEnd: (s) => s.prefs.get('planLunchEnd', 900),
  notify: (s) => s.prefs.get('planNotifications', true),
  save(s, p) {
    s.prefs.set('planDayStart', p.dayStart); s.prefs.set('planDayEnd', p.dayEnd);
    s.prefs.set('planLunchStart', p.lunchStart); s.prefs.set('planLunchEnd', p.lunchEnd);
  },
};

export const todayId = (now = new Date()) => ymd(now);
export const planDate = (p) => parseYmd(p.id) ?? startOfDay();
export const getPlan = (store, id) => store.data.plans.find((p) => p.id === id);

/** Called after a plan is saved; the UI sets this to reschedule reminders. */
export const hooks = { onPlanSaved: null };

/** Creates today's plan if there isn't one yet (on launch, on focus and at midnight). */
export function ensureTodayPlan(store, now = new Date()) {
  const id = ymd(now);
  if (getPlan(store, id)) return;
  const p = newPlan(id);
  p.dayStart = PlanDefaults.dayStart(store);
  p.dayEnd = PlanDefaults.dayEnd(store);
  p.lunchStart = PlanDefaults.lunchStart(store);
  p.lunchEnd = PlanDefaults.lunchEnd(store);
  savePlan(store, schedule(store, p, now));
}

/** Applies a change to a plan and rebuilds it from the current time. */
export function updatePlan(store, id, change = () => {}, now = new Date()) {
  const current = getPlan(store, id);
  if (!current) return;
  const p = structuredClone(current);
  change(p);
  savePlan(store, schedule(store, p, now));
}
export const replan = (store, id, now = new Date()) => updatePlan(store, id, () => {}, now);

/** Moves a task one place earlier or later. */
export function movePlanTask(store, taskId, up, planId, now = new Date()) {
  const p = getPlan(store, planId);
  if (!p) return;
  const nowMin = minutesNow(p, now);
  const order = [];
  for (const b of p.blocks) if (b.kind === 'task' && b.end > nowMin && b.taskId && !order.includes(b.taskId)) order.push(b.taskId);
  for (const id of p.overflow) if (!order.includes(id)) order.push(id);
  const i = order.indexOf(taskId), j = up ? i - 1 : i + 1;
  if (i < 0 || j < 0 || j >= order.length) return;
  [order[i], order[j]] = [order[j], order[i]];
  updatePlan(store, planId, (x) => { x.manualOrder = order; }, now);
}

function savePlan(store, p) {
  store.commit((d) => {
    const i = d.plans.findIndex((x) => x.id === p.id);
    if (i >= 0) d.plans[i] = p; else d.plans.push(p);
    const cutoff = ymd(addDays(new Date(), -14)); // keep two weeks
    d.plans = d.plans.filter((x) => x.id >= cutoff).sort((a, b) => (a.id < b.id ? -1 : 1));
  });
  if (p.id === todayId()) hooks.onPlanSaved?.(p);
}

// ---------------------------------------------------------------- Inputs

export function minutesNow(p, now = new Date()) {
  const today = ymd(now);
  if (p.id < today) return 24 * 60;
  if (p.id > today) return 0;
  const d = new Date(now);
  return d.getHours() * 60 + d.getMinutes();
}

/** Open tasks from the most recent earlier plan that were scheduled but not finished. */
export function carriedOverIds(store, beforeId) {
  const prev = store.data.plans.filter((p) => p.id < beforeId).sort((a, b) => (a.id < b.id ? 1 : -1))[0];
  if (!prev) return new Set();
  const planned = new Set(prev.blocks.filter((b) => b.kind === 'task' && b.taskId).map((b) => b.taskId));
  return new Set([...planned].filter((id) => isOpen(store.task(id)?.status)));
}

/** My open task blocked by someone else's open task: it becomes a follow-up instead. */
export const isWaitingOnOthers = (store, t) => store.openBlockers(t).some((b) => !store.isMine(b));

/** Minutes still needed (at least 15 or the whole estimate if shorter), rounded up to 5. */
export function remainingMinutes(t, credited = 0) {
  const est = t.estimateMinutes ?? PlanDefaults.fallbackMinutes;
  const worked = Math.max(Math.floor(t.timeSpent / 60), credited);
  const left = Math.max(Math.min(est, 15), est - worked);
  return Math.ceil(left / 5) * 5;
}

function lexCompare(a, b) {
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return a[i] < b[i] ? -1 : 1;
  return 0;
}

/** Tasks to schedule, in the order they'll be placed. */
export function planCandidates(store, p) {
  const carried = carriedOverIds(store, p.id);
  const today = planDate(p);
  const tasks = store.data.tasks.filter((t) => store.isMine(t) && isOpen(t.status) && !p.skipped.includes(t.id) && !isWaitingOnOthers(store, t));
  const key = (t) => {
    const mi = p.manualOrder.indexOf(t.id);
    const due = t.dueDate ? daysBetween(today, t.dueDate) : 10000;
    return [
      mi < 0 ? Number.MAX_SAFE_INTEGER : mi,
      carried.has(t.id) ? 0 : 1,
      store.openDependents(t).some((x) => !store.isMine(x)) ? 0 : 1,
      due < 0 ? 0 : 1,
      due === 0 ? 0 : 1,
      t.status === 'in_progress' ? 0 : 1,
      -priorityRank(t.priority),
      due,
      t.number,
    ];
  };
  return tasks.map((t) => [key(t), t]).sort((a, b) => lexCompare(a[0], b[0])).map((x) => x[1]);
}

/** People to check on: blockers of my tasks, and others' tasks overdue or due by tomorrow. */
export function followUps(store, p) {
  const order = [], items = {};
  const meId = store.me?.id;
  const add = (t, reason) => {
    const pid = t.owners.map((o) => o.personId).find((id) => id !== meId);
    if (!pid) return;
    if (!items[pid]) { order.push(pid); items[pid] = []; }
    if (!items[pid].some((i) => i.taskId === t.id)) items[pid].push({ taskId: t.id, reason });
  };
  for (const mine of store.myOpen) for (const b of store.openBlockers(mine)) if (!store.isMine(b)) add(b, `You're waiting on it for T-${mine.number}`);
  const day = planDate(p), tomorrowEnd = addDays(day, 2);
  for (const t of store.othersOpen) {
    if (!t.dueDate) continue;
    const due = new Date(t.dueDate);
    if (due >= tomorrowEnd) continue;
    add(t, due < day ? `Overdue since ${friendly(due)}` : `Due ${friendly(due).toLowerCase()}`);
  }
  return order.map((pid) => ({ personId: pid, items: items[pid] }));
}

// ---------------------------------------------------------------- Scheduling

/**
 * Rebuilds a plan from `now`: the past is kept as history, then the follow-up check-in and tasks are
 * packed into the free time around lunch and meetings. Tasks split across gaps when needed;
 * what doesn't fit goes to `overflow` and is planned first thing next morning.
 */
export function schedule(store, input, now = new Date()) {
  const p = structuredClone(input);
  const nowMin = minutesNow(p, now);
  const startMin = Math.min(p.dayEnd, Math.max(p.dayStart, Math.ceil(nowMin / 5) * 5));

  // A block running right now counts as worked time for its task.
  for (const b of p.blocks) {
    if (b.kind === 'task' && b.start < startMin && b.end > startMin && b.taskId) {
      p.credited[b.taskId] = (p.credited[b.taskId] ?? 0) + (startMin - b.start);
    }
  }

  const history = [];
  for (const b of p.blocks) {
    if ((b.kind === 'task' || b.kind === 'followUp') && b.start < startMin) {
      const h = { ...b, end: Math.min(b.end, startMin) };
      if (h.end > h.start) history.push(h);
    }
  }

  const fixed = [];
  if (p.lunchEnd > p.lunchStart) fixed.push(newBlock('lunch', p.lunchStart, p.lunchEnd, { title: 'Lunch' }));
  for (const m of p.meetings) if (m.end > m.start) fixed.push(newBlock('meeting', m.start, m.end, { title: m.title, meetingId: m.id }));

  const busy = [...fixed, ...history].map((b) => ({ s: b.start, e: b.end }));
  const freeIntervals = () => {
    const out = [];
    let cursor = startMin;
    for (const b of [...busy].sort((a, b2) => a.s - b2.s)) {
      if (b.e <= cursor) continue;
      if (b.s > cursor) out.push({ s: cursor, e: Math.min(b.s, p.dayEnd) });
      cursor = Math.max(cursor, b.e);
      if (cursor >= p.dayEnd) break;
    }
    if (cursor < p.dayEnd) out.push({ s: cursor, e: p.dayEnd });
    return out.filter((x) => x.e > x.s);
  };

  const placed = [];
  const fu = followUps(store, p);
  if (fu.length && !history.some((h) => h.kind === 'followUp')) {
    const len = Math.min(30, 5 + 5 * fu.length);
    const preferred = Math.max(p.lunchEnd, startMin);
    const slots = freeIntervals();
    let start = null;
    const after = slots.find((x) => Math.max(x.s, preferred) + len <= x.e);
    if (after) start = Math.max(after.s, preferred);
    else { const last = [...slots].reverse().find((x) => x.e - x.s >= len); if (last) start = last.s; }
    if (start != null) {
      placed.push(newBlock('followUp', start, start + len, { title: "Check on others' tasks", followUps: fu }));
      busy.push({ s: start, e: start + len });
    }
  }

  const carried = carriedOverIds(store, p.id);
  const gaps = freeIntervals();
  let gi = 0, pos = gaps[0]?.s ?? p.dayEnd;
  const overflow = [];
  for (const t of planCandidates(store, p)) {
    let need = remainingMinutes(t, p.credited[t.id] ?? 0);
    while (need > 0 && gi < gaps.length) {
      const chunk = Math.min(need, gaps[gi].e - pos);
      if (chunk < Math.min(need, 15)) { // skip gaps too short to be useful
        gi++;
        if (gi < gaps.length) pos = gaps[gi].s;
        continue;
      }
      placed.push(newBlock('task', pos, pos + chunk, { title: t.title, taskId: t.id, carriedOver: carried.has(t.id) }));
      pos += chunk;
      need -= chunk;
      if (pos >= gaps[gi].e) { gi++; if (gi < gaps.length) pos = gaps[gi].s; }
    }
    if (need > 0) overflow.push(t.id);
  }

  // Join back-to-back pieces of the same task, then number split parts.
  let blocks = [];
  for (const b of [...history, ...fixed, ...placed].sort((a, b2) => a.start - b2.start)) {
    const last = blocks[blocks.length - 1];
    if (b.kind === 'task' && last?.kind === 'task' && last.taskId === b.taskId && last.end === b.start) last.end = b.end;
    else blocks.push({ ...b });
  }
  const partsByTask = {};
  for (const b of blocks) if (b.kind === 'task' && b.taskId) partsByTask[b.taskId] = (partsByTask[b.taskId] ?? 0) + 1;
  const seen = {};
  for (const b of blocks) {
    if (b.kind !== 'task' || !b.taskId) continue;
    delete b.part; delete b.parts;
    if (partsByTask[b.taskId] > 1) { seen[b.taskId] = (seen[b.taskId] ?? 0) + 1; b.part = seen[b.taskId]; b.parts = partsByTask[b.taskId]; }
  }

  // Remaining gaps of 10+ minutes show as free time.
  const free = [];
  let cursor = startMin;
  for (const b of blocks) {
    if (b.end <= cursor) continue;
    if (b.start - cursor >= 10 && cursor < p.dayEnd) free.push(newBlock('free', cursor, Math.min(b.start, p.dayEnd), { title: 'Free' }));
    cursor = Math.max(cursor, b.end);
  }
  if (p.dayEnd - cursor >= 10) free.push(newBlock('free', cursor, p.dayEnd, { title: 'Free' }));
  blocks = [...blocks, ...free].sort((a, b2) => a.start - b2.start);

  p.blocks = blocks;
  p.overflow = overflow;
  p.plannedAt = iso(now);
  return p;
}

// ---------------------------------------------------------------- Status

export function unplannedCount(store, p) {
  const inPlan = new Set([...p.blocks.map((b) => b.taskId).filter(Boolean), ...p.overflow]);
  return planCandidates(store, p).filter((t) => !inPlan.has(t.id)).length;
}

/** Past task blocks whose task is still open and has no later block today. */
export function missedBlocks(store, p, now = new Date()) {
  const nowMin = minutesNow(p, now);
  const later = new Set(p.blocks.filter((b) => b.kind === 'task' && b.end > nowMin).map((b) => b.taskId));
  const seen = new Set();
  return p.blocks.filter((b) => {
    if (b.kind !== 'task' || b.end > nowMin || !b.taskId || later.has(b.taskId) || seen.has(b.taskId)) return false;
    if (!isOpen(store.task(b.taskId)?.status)) return false;
    seen.add(b.taskId);
    return true;
  });
}

export const waitingTasks = (store) => store.myOpen.filter((t) => isWaitingOnOthers(store, t));
