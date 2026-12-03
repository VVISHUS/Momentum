// Data model and store. The file format matches the macOS app's tracker-v2.json exactly
// (uppercase UUIDs, ISO-8601 dates without milliseconds, same field names), so a data file can be
// copied between the Mac and Windows versions.

export const uuid = () => crypto.randomUUID().toUpperCase();

/** ISO-8601 like Swift's JSONEncoder (.iso8601): "2026-12-03T05:35:14Z" — no milliseconds. */
export const iso = (d = new Date()) => new Date(d).toISOString().replace(/\.\d{3}Z$/, 'Z');

export const STATUSES = [
  { id: 'todo', label: 'To do' },
  { id: 'in_progress', label: 'In progress' },
  { id: 'done', label: 'Done' },
  { id: 'cancelled', label: 'Cancelled' },
];
export const statusLabel = (s) => STATUSES.find((x) => x.id === s)?.label ?? s;
export const isOpen = (s) => s === 'todo' || s === 'in_progress';

export const PRIORITIES = [
  { id: 'urgent', label: 'Urgent', rank: 3 },
  { id: 'high', label: 'High', rank: 2 },
  { id: 'medium', label: 'Medium', rank: 1 },
  { id: 'low', label: 'Low', rank: 0 },
];
export const priorityRank = (p) => PRIORITIES.find((x) => x.id === p)?.rank ?? 1;
export const priorityLabel = (p) => PRIORITIES.find((x) => x.id === p)?.label ?? p;

// ---------------------------------------------------------------- Dates & text

const pad = (n) => String(n).padStart(2, '0');

/** yyyy-MM-dd in local time. */
export function ymd(date) {
  const d = new Date(date);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}

/** Local midnight for yyyy-MM-dd, or null if invalid. */
export function parseYmd(s) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(s ?? '').trim());
  if (!m) return null;
  const d = new Date(+m[1], +m[2] - 1, +m[3]);
  return d.getMonth() === +m[2] - 1 && d.getDate() === +m[3] ? d : null;
}

export const startOfDay = (d = new Date()) => { const x = new Date(d); x.setHours(0, 0, 0, 0); return x; };
export const addDays = (d, n) => { const x = new Date(d); x.setDate(x.getDate() + n); return x; };
export const addMinutes = (d, n) => new Date(new Date(d).getTime() + n * 60000);
/** Whole days from a to b, truncated toward zero (like Calendar.dateComponents([.day])). */
export const daysBetween = (a, b) => Math.trunc((new Date(b) - new Date(a)) / 86400000);

export const WEEKDAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
export const weekdayYmd = (d) => `${WEEKDAYS[new Date(d).getDay()]}, ${ymd(d)}`;

export function friendly(date) {
  const d = startOfDay(date), today = startOfDay();
  const diff = Math.round((d - today) / 86400000);
  if (diff === 0) return 'Today';
  if (diff === 1) return 'Tomorrow';
  if (diff === -1) return 'Yesterday';
  return new Date(date).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
}
export const shortDate = (d) => new Date(d).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });
export const dateTime = (d) => new Date(d).toLocaleString(undefined, { day: 'numeric', month: 'short', year: 'numeric', hour: 'numeric', minute: '2-digit' });

/** "45m", "1h 30m", "2h". */
export function minutesText(m) {
  m = Math.round(m);
  const h = Math.floor(m / 60), r = m % 60;
  if (h === 0) return `${r}m`;
  return r === 0 ? `${h}h` : `${h}h ${r}m`;
}
export const spentText = (sec) => (sec < 60 ? '<1m' : minutesText(Math.floor(sec / 60)));
export function clockText(sec) {
  const s = Math.max(0, Math.ceil(sec));
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), r = s % 60;
  return h > 0 ? `${h}:${pad(m)}:${pad(r)}` : `${pad(m)}:${pad(r)}`;
}
/** "10:00 AM" for minutes after midnight. */
export function clock(minutes) {
  const d = new Date(2000, 0, 1, 0, 0);
  d.setMinutes(minutes);
  return d.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' });
}

export const taskKey = (t) => `T-${t.number}`;
export const ownerIds = (t) => t.owners.map((o) => o.personId);
export const isOwnedBy = (t, pid) => pid != null && ownerIds(t).includes(pid);
export function isOverdue(t) {
  return !!t.dueDate && isOpen(t.status) && new Date(t.dueDate) < startOfDay();
}
export function matchKeys(p) {
  const keys = [p.name, ...p.aliases];
  const first = p.name.split(' ')[0];
  if (first) keys.push(first);
  return keys.map((k) => k.toLowerCase().trim()).filter(Boolean);
}

// ---------------------------------------------------------------- Normalising (decode with defaults)

const D = (v, f) => (v === undefined || v === null ? f : v);
const arr = (v) => (Array.isArray(v) ? v : []);

const normPerson = (p) => ({ id: D(p.id, uuid()), name: D(p.name, 'Unnamed'), aliases: arr(p.aliases), isMe: D(p.isMe, false), email: D(p.email, '') });

function normOwnership(o) {
  const r = { id: D(o.id, uuid()), personId: o.personId, responsibility: D(o.responsibility, '') };
  if (typeof o.share === 'number') r.share = o.share;
  return r;
}
const normNote = (n) => ({ id: D(n.id, uuid()), date: D(n.date, iso()), text: D(n.text, '') });

function normEstimate(e) {
  if (!e || typeof e.minutes !== 'number' || typeof e.reason !== 'string' || !e.source || typeof e.model !== 'string') return undefined;
  const r = { minutes: e.minutes, reason: e.reason, thoughts: D(e.thoughts, ''), source: e.source, model: e.model, date: D(e.date, iso()) };
  if (e.meetingTitle) r.meetingTitle = e.meetingTitle;
  return r;
}

export function normTask(t) {
  const r = {
    id: D(t.id, uuid()), number: t.number, title: D(t.title, ''), details: D(t.details, ''),
    owners: t.owners ? arr(t.owners).filter((o) => o?.personId).map(normOwnership) : (t.ownerId ? [normOwnership({ personId: t.ownerId })] : []),
    status: D(t.status, 'todo'), priority: D(t.priority, 'medium'),
    blockedBy: arr(t.blockedBy), meetingIds: arr(t.meetingIds), notes: arr(t.notes).map(normNote),
    createdAt: D(t.createdAt, iso()), updatedAt: D(t.updatedAt, iso()), timeSpent: D(t.timeSpent, 0),
  };
  if (t.dueDate) r.dueDate = t.dueDate;
  if (typeof t.estimateMinutes === 'number') r.estimateMinutes = t.estimateMinutes;
  const ei = normEstimate(t.estimateInfo);
  if (ei) r.estimateInfo = ei;
  if (t.deletedAt) r.deletedAt = t.deletedAt;
  return r;
}

const normMeeting = (m) => ({
  id: D(m.id, uuid()), title: D(m.title, 'Meeting'), date: D(m.date, iso()), text: D(m.text, ''), summary: D(m.summary, ''),
  changeCount: D(m.changeCount, 0), processedAt: D(m.processedAt, iso()), attachments: arr(m.attachments),
  model: D(m.model, ''), geminiCalls: D(m.geminiCalls, 0), reasoning: D(m.reasoning, ''),
});

export function newBlock(kind, start, end, extra = {}) {
  return { id: uuid(), kind, start, end, title: '', carriedOver: false, followUps: [], ...extra };
}
function normBlock(b) {
  const r = newBlock(b.kind, b.start, b.end, { id: D(b.id, uuid()), title: D(b.title, ''), carriedOver: D(b.carriedOver, false), followUps: arr(b.followUps) });
  for (const k of ['taskId', 'meetingId', 'part', 'parts']) if (b[k] != null) r[k] = b[k];
  return r;
}

export function newPlan(id) {
  return { id, dayStart: 600, dayEnd: 1080, lunchStart: 840, lunchEnd: 900, meetings: [], blocks: [], overflow: [], manualOrder: [], skipped: [], credited: {}, plannedAt: iso() };
}
function normPlan(p) {
  // Swift encodes [UUID: Int] as a flat array: [key, value, key, value, ...].
  let credited = {};
  if (Array.isArray(p.credited)) for (let i = 0; i + 1 < p.credited.length; i += 2) credited[p.credited[i]] = p.credited[i + 1];
  else if (p.credited && typeof p.credited === 'object') credited = { ...p.credited };
  return {
    ...newPlan(p.id), ...p, meetings: arr(p.meetings), blocks: arr(p.blocks).map(normBlock), overflow: arr(p.overflow),
    manualOrder: arr(p.manualOrder), skipped: arr(p.skipped), credited, plannedAt: D(p.plannedAt, iso()),
  };
}

export function normalize(raw) {
  raw = raw && typeof raw === 'object' ? raw : {};
  let plans = [];
  try { plans = arr(raw.plans).filter((p) => p?.id).map(normPlan); } catch { plans = []; }
  return {
    people: arr(raw.people).map(normPerson),
    tasks: arr(raw.tasks).filter((t) => typeof t.number === 'number').map(normTask),
    meetings: arr(raw.meetings).map(normMeeting),
    deletedTasks: arr(raw.deletedTasks).filter((t) => typeof t.number === 'number').map(normTask),
    plans,
    nextNumber: D(raw.nextNumber, 1),
  };
}

/** JSON in the macOS app's format. */
export function serialize(data) {
  const out = {
    ...data,
    plans: data.plans.map((p) => ({ ...p, credited: Object.entries(p.credited).flat() })),
  };
  return JSON.stringify(out, null, 2);
}

// ---------------------------------------------------------------- Store

export class Store {
  /**
   * @param raw parsed tracker-v2.json (or null)
   * @param opts.persist (json) => void, called after every change
   * @param opts.prefs { get(key, fallback), set(key, value) } for small settings
   * @param opts.meName name for the "me" person when the file has none
   */
  constructor(raw, { persist = () => {}, prefs, meName = 'Me' } = {}) {
    this.data = normalize(raw);
    this.persist = persist;
    this.prefs = prefs ?? memoryPrefs();
    this.listeners = new Set();
    if (!this.data.people.some((p) => p.isMe)) {
      this.data.people.unshift(normPerson({ name: meName || 'Me', isMe: true }));
      this.save();
    }
  }

  subscribe(fn) { this.listeners.add(fn); return () => this.listeners.delete(fn); }
  save() { this.persist(serialize(this.data)); }
  /** Applies a change, saves and notifies the UI. */
  commit(fn) {
    const r = fn(this.data);
    this.save();
    for (const l of this.listeners) l();
    return r;
  }
  replaceAll(raw) { this.commit(() => { this.data = normalize(raw); }); }

  // Lookups
  get people() { return this.data.people; }
  get tasks() { return this.data.tasks; }
  get me() { return this.data.people.find((p) => p.isMe); }
  person(id) { return id ? this.data.people.find((p) => p.id === id) : undefined; }
  task(id) { return this.data.tasks.find((t) => t.id === id); }
  taskByKey(key) {
    const k = String(key).toUpperCase().trim();
    return this.data.tasks.find((t) => taskKey(t) === k);
  }
  findPerson(raw) {
    const q = String(raw).toLowerCase().trim();
    if (!q) return undefined;
    if (['me', 'i', 'myself', 'user', 'the user'].includes(q)) return this.me;
    const exact = this.data.people.find((p) => p.name.toLowerCase() === q || p.aliases.map((a) => a.toLowerCase()).includes(q));
    return exact ?? this.data.people.find((p) => matchKeys(p).includes(q));
  }
  ownerName(t) {
    const names = ownerIds(t).map((id) => this.person(id)?.name).filter(Boolean);
    return names.length ? names.join(', ') : 'Unassigned';
  }
  ownersDetail(t) {
    if (!t.owners.length) return 'Unassigned';
    return t.owners.map((o) => {
      const p = this.person(o.personId);
      if (!p) return null;
      let s = p.name;
      if (o.share != null) s += ` ${o.share}%`;
      if (o.responsibility) s += ` (${o.responsibility})`;
      return s;
    }).filter(Boolean).join(', ');
  }
  isMine(t) { return isOwnedBy(t, this.me?.id); }
  openBlockers(t) { return t.blockedBy.map((id) => this.task(id)).filter((b) => b && isOpen(b.status)); }
  openDependents(t) { return this.data.tasks.filter((x) => isOpen(x.status) && x.blockedBy.includes(t.id)); }
  openTasksOf(pid) { return Store.sorted(this.data.tasks.filter((t) => isOpen(t.status) && isOwnedBy(t, pid))); }

  static sorted(tasks) {
    return [...tasks].sort((a, b) => {
      const pr = priorityRank(b.priority) - priorityRank(a.priority);
      if (pr) return pr;
      const da = a.dueDate ? Date.parse(a.dueDate) : null, db = b.dueDate ? Date.parse(b.dueDate) : null;
      if (da != null && db != null && da !== db) return da - db;
      if (da != null && db == null) return -1;
      if (da == null && db != null) return 1;
      return b.number - a.number;
    });
  }
  get myOpen() { return Store.sorted(this.data.tasks.filter((t) => this.isMine(t) && isOpen(t.status))); }
  get blockingOthers() { return this.myOpen.filter((t) => this.openDependents(t).some((d) => !this.isMine(d))); }
  get waitingOnOthers() { return this.myOpen.filter((t) => this.openBlockers(t).some((b) => !this.isMine(b))); }
  get othersOpen() { return Store.sorted(this.data.tasks.filter((t) => !this.isMine(t) && isOpen(t.status))); }
  get allOpen() { return Store.sorted(this.data.tasks.filter((t) => isOpen(t.status))); }
  get closed() { return this.data.tasks.filter((t) => !isOpen(t.status)).sort((a, b) => Date.parse(b.updatedAt) - Date.parse(a.updatedAt)); }
  get deletedTasks() {
    return [...this.data.deletedTasks].sort((a, b) => Date.parse(b.deletedAt ?? 0) - Date.parse(a.deletedAt ?? 0));
  }

  // Mutations
  updateTask(id, fn) {
    this.commit((d) => {
      const t = d.tasks.find((x) => x.id === id);
      if (!t) return;
      fn(t);
      t.updatedAt = iso();
    });
  }
  addTask(title, ownerId) {
    return this.commit((d) => {
      const t = normTask({ number: d.nextNumber, title, owners: ownerId ? [{ personId: ownerId }] : [] });
      d.nextNumber += 1;
      d.tasks.push(t);
      return t;
    });
  }
  toggleDone(id) { this.updateTask(id, (t) => { t.status = t.status === 'done' ? 'todo' : 'done'; }); }

  /** Moves a task to Recently Deleted. Dependency links are kept so a restore brings them back. */
  deleteTask(id) {
    this.commit((d) => {
      const i = d.tasks.findIndex((t) => t.id === id);
      if (i < 0) return;
      const [t] = d.tasks.splice(i, 1);
      t.deletedAt = iso();
      d.deletedTasks.push(t);
    });
  }
  restoreTask(id) {
    this.commit((d) => {
      const i = d.deletedTasks.findIndex((t) => t.id === id);
      if (i < 0) return;
      const [t] = d.deletedTasks.splice(i, 1);
      delete t.deletedAt;
      t.notes.push(normNote({ text: 'Restored from Recently Deleted' }));
      t.updatedAt = iso();
      d.tasks.push(t);
    });
  }
  /** Permanently removes deleted tasks and every link to them. */
  purgeTasks(ids) {
    const set = new Set(ids);
    this.commit((d) => {
      d.deletedTasks = d.deletedTasks.filter((t) => !set.has(t.id));
      for (const t of [...d.tasks, ...d.deletedTasks]) t.blockedBy = t.blockedBy.filter((b) => !set.has(b));
    });
  }
  logTime(seconds, id, finished) {
    if (seconds < 1) return;
    this.updateTask(id, (t) => {
      t.timeSpent += seconds;
      t.notes.push(normNote({ text: `${finished ? 'Finished' : 'Stopped'} timer after ${spentText(seconds)} of focus` }));
    });
  }
  addPerson(name, aliases = []) {
    return this.commit((d) => { const p = normPerson({ name, aliases }); d.people.push(p); return p; });
  }
  updatePerson(id, fn) { this.commit((d) => { const p = d.people.find((x) => x.id === id); if (p) fn(p); }); }
  deletePerson(id) {
    this.commit((d) => {
      d.people = d.people.filter((p) => p.id !== id);
      for (const t of d.tasks) t.owners = t.owners.filter((o) => o.personId !== id);
    });
  }
  setMe(id) { this.commit((d) => { for (const p of d.people) p.isMe = p.id === id; }); }
  recordEmailShare(personId, email, taskIds) {
    this.commit((d) => {
      const p = d.people.find((x) => x.id === personId);
      if (p) p.email = email;
      for (const t of d.tasks) if (taskIds.includes(t.id)) t.notes.push(normNote({ text: `Emailed to ${email}` }));
    });
  }
  deleteMeeting(id) { this.commit((d) => { d.meetings = d.meetings.filter((m) => m.id !== id); }); }

  /**
   * Applies accepted agent proposals in one write (people → new tasks → updates → dependencies).
   * `attachments` are file names already saved for `meetingId`. Returns the number of changes applied.
   */
  apply(changes, { meetingId = uuid(), title, date, text, summary, attachments = [], model = '', geminiCalls = 0, reasoning = '' }) {
    return this.commit((d) => {
      const meeting = normMeeting({ id: meetingId, title, date: iso(date), text, summary, attachments, model, geminiCalls, reasoning });
      const source = `“${title}”`;
      const newIds = {};
      let applied = 0;
      const estimateInfo = (minutes, reason) => ({ minutes, reason, thoughts: '', source: 'meeting_agent', model, date: iso(), meetingTitle: title });
      const personId = (name) => {
        const q = name.toLowerCase();
        const found = d.people.find((p) => matchKeys(p).includes(q));
        if (found) return found.id;
        const p = normPerson({ name });
        d.people.push(p);
        return p.id;
      };
      const ownerships = (drafts) => {
        const out = [];
        for (const o of drafts) {
          const pid = personId(o.name);
          if (out.some((x) => x.personId === pid)) continue;
          out.push(normOwnership({ personId: pid, share: o.share, responsibility: o.responsibility }));
        }
        return out;
      };
      const resolve = (ref) => (ref.startsWith('NEW-') ? newIds[ref] : ref);
      const touch = (t, note) => {
        t.notes.push(normNote({ text: note }));
        if (!t.meetingIds.includes(meeting.id)) t.meetingIds.push(meeting.id);
        t.updatedAt = iso();
      };
      const ev = (e) => (e ? ` — ${e}` : '');
      const keyOf = (id) => { const t = d.tasks.find((x) => x.id === id); return t ? taskKey(t) : '?'; };

      for (const c of changes) {
        if (c.kind !== 'addPerson') continue;
        if (d.people.some((p) => p.name.toLowerCase() === c.name.toLowerCase())) continue;
        d.people.push(normPerson({ name: c.name, aliases: c.aliases }));
        applied++;
      }
      for (const c of changes) {
        if (c.kind !== 'createTask') continue;
        const dr = c.draft;
        const t = normTask({ number: d.nextNumber, title: dr.title, details: dr.details, status: dr.status, priority: dr.priority });
        d.nextNumber += 1;
        t.owners = ownerships(dr.owners);
        if (dr.due) t.dueDate = iso(dr.due);
        if (dr.estimateMinutes != null) { t.estimateMinutes = dr.estimateMinutes; t.estimateInfo = estimateInfo(dr.estimateMinutes, dr.estimateReason); }
        t.meetingIds = [meeting.id];
        t.notes = [normNote({ text: `Created from ${source}${ev(c.evidence)}` })];
        d.tasks.push(t);
        newIds[c.tempKey] = t.id;
        applied++;
      }
      for (const c of changes) {
        if (c.kind !== 'updateTask') continue;
        const t = d.tasks.find((x) => x.id === c.taskId);
        if (!t) continue;
        const p = c.patch;
        if (p.title != null) t.title = p.title;
        if (p.details != null) t.details = p.details;
        if (p.owners) t.owners = ownerships(p.owners);
        if (p.status) t.status = p.status;
        if (p.priority) t.priority = p.priority;
        if (p.clearDue) delete t.dueDate; else if (p.due) t.dueDate = iso(p.due);
        if (p.estimateMinutes != null) { t.estimateMinutes = p.estimateMinutes; t.estimateInfo = estimateInfo(p.estimateMinutes, p.estimateReason ?? ''); }
        touch(t, `${p.note ?? 'Updated'} (from ${source})${ev(c.evidence)}`);
        applied++;
      }
      for (const c of changes) {
        if (c.kind !== 'addDependency' && c.kind !== 'removeDependency') continue;
        const a = resolve(c.blocked), b = resolve(c.blocking);
        if (!a || !b || a === b) continue;
        const t = d.tasks.find((x) => x.id === a);
        if (!t) continue;
        if (c.kind === 'addDependency' && !t.blockedBy.includes(b)) {
          t.blockedBy.push(b);
          touch(t, `Now blocked by ${keyOf(b)} (from ${source})${ev(c.evidence)}`);
          applied++;
        } else if (c.kind === 'removeDependency' && t.blockedBy.includes(b)) {
          t.blockedBy = t.blockedBy.filter((x) => x !== b);
          touch(t, `No longer blocked by ${keyOf(b)} (from ${source})${ev(c.evidence)}`);
          applied++;
        }
      }
      meeting.changeCount = applied;
      d.meetings.unshift(meeting);
      return applied;
    });
  }
}

export function memoryPrefs(init = {}) {
  const m = new Map(Object.entries(init));
  return { get: (k, f) => (m.has(k) ? m.get(k) : f), set: (k, v) => m.set(k, v) };
}
