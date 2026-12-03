// One countdown timer for the task you're working on. Counts down from the task's suggested time,
// survives restarts (saved in localStorage) and logs focused time on the task when it ends or is stopped.

const KEY = 'focusTimerSession';

export class FocusTimer {
  constructor(store, { storage = globalThis.localStorage, onFinish = () => {}, now = () => Date.now() } = {}) {
    this.store = store;
    this.storage = storage;
    this.onFinish = onFinish;
    this.clock = now;
    this.listeners = new Set();
    this.session = null; // { taskId, total (s), endDate (ms) | null, pausedRemaining (s) | null }
    this.finished = null; // { taskId, seconds }
    this.ticker = null;
    try { this.session = JSON.parse(this.storage?.getItem(KEY) ?? 'null'); } catch { this.session = null; }
    if (this.session) { this.startTicking(); this.tick(); }
  }

  subscribe(fn) { this.listeners.add(fn); return () => this.listeners.delete(fn); }
  emit() { for (const l of this.listeners) l(); }
  persist() {
    try {
      if (this.session) this.storage?.setItem(KEY, JSON.stringify(this.session));
      else this.storage?.removeItem(KEY);
    } catch { /* storage unavailable */ }
  }
  set(session) { this.session = session; this.persist(); this.emit(); }

  get isRunning() { return !!this.session?.endDate; }
  get isPaused() { return !!this.session && !this.session.endDate; }
  isActive(taskId) { return this.session?.taskId === taskId; }
  get remaining() {
    const s = this.session;
    if (!s) return 0;
    if (s.endDate) return Math.max(0, (s.endDate - this.clock()) / 1000);
    return s.pausedRemaining ?? 0;
  }
  get elapsed() { return Math.max(0, (this.session?.total ?? 0) - this.remaining); }
  get progress() { const t = this.session?.total ?? 0; return t > 0 ? Math.min(1, this.elapsed / t) : 0; }

  start(taskId, minutes) {
    if (this.session) this.stop(); // log whatever ran on the previous task
    const total = Math.max(1, minutes) * 60;
    this.finished = null;
    const t = this.store.task(taskId);
    if (t?.status === 'todo') this.store.updateTask(taskId, (x) => { x.status = 'in_progress'; });
    this.set({ taskId, total, endDate: this.clock() + total * 1000, pausedRemaining: null });
    this.startTicking();
  }
  pause() {
    const s = this.session;
    if (!s?.endDate) return;
    this.set({ ...s, pausedRemaining: this.remaining, endDate: null });
  }
  resume() {
    const s = this.session;
    if (!s || s.endDate) return;
    this.set({ ...s, endDate: this.clock() + (s.pausedRemaining ?? 0) * 1000, pausedRemaining: null });
  }
  add(minutes) {
    const s = this.session;
    if (!s) return;
    const extra = minutes * 60;
    this.set(s.endDate
      ? { ...s, total: s.total + extra, endDate: s.endDate + extra * 1000 }
      : { ...s, total: s.total + extra, pausedRemaining: (s.pausedRemaining ?? 0) + extra });
  }
  /** Stops early and logs the time spent so far. */
  stop() {
    const s = this.session;
    if (!s) return;
    const spent = this.elapsed;
    this.stopTicking();
    this.set(null);
    this.store.logTime(spent, s.taskId, false);
  }

  startTicking() { if (!this.ticker) this.ticker = setInterval(() => this.tick(), 500); }
  stopTicking() { clearInterval(this.ticker); this.ticker = null; }

  tick() {
    const s = this.session;
    if (!s) { this.stopTicking(); return; }
    if (!this.store.task(s.taskId)) { this.stopTicking(); this.set(null); return; } // task was deleted
    if (s.endDate && this.remaining <= 0) this.complete(s);
    else this.emit();
  }

  complete(s) {
    this.stopTicking();
    this.session = null;
    this.persist();
    this.store.logTime(s.total, s.taskId, true);
    this.finished = { taskId: s.taskId, seconds: s.total };
    this.onFinish(this.finished);
    this.emit();
  }

  dismissFinished() { this.finished = null; this.emit(); }
}
