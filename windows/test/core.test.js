// Logic tests (no Electron needed): node --test test/
// Set MOMENTUM_TEST_DATA to a copy of a real tracker-v2.json to also test against real data.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { Store, normalize, serialize, memoryPrefs, iso, ymd, taskKey } from '../src/model.js';
import * as P from '../src/planner.js';
import { MeetingAgent, suggestEstimate } from '../src/agent.js';
import { FocusTimer } from '../src/timer.js';
import { matchesQuery, matchesCreated, matchesDuration, applySort } from '../src/ui/filters.js';

const realPath = process.env.MOMENTUM_TEST_DATA;
const real = realPath && fs.existsSync(realPath) ? JSON.parse(fs.readFileSync(realPath, 'utf8')) : null;

function sample() {
  const me = 'AAAAAAAA-0000-0000-0000-000000000001', rahul = 'AAAAAAAA-0000-0000-0000-000000000002';
  const t = (n, title, owner, extra = {}) => ({ id: `BBBBBBBB-0000-0000-0000-${String(n).padStart(12, '0')}`, number: n, title, owners: [{ id: `CCCCCCCC-0000-0000-0000-${String(n).padStart(12, '0')}`, personId: owner, responsibility: '' }], createdAt: '2026-12-01T10:00:00Z', updatedAt: '2026-12-01T10:00:00Z', ...extra });
  return {
    people: [{ id: me, name: 'Vaibhav Singh', isMe: true }, { id: rahul, name: 'Rahul', aliases: ['RK'] }],
    tasks: [
      t(1, 'Write eval report', me, { estimateMinutes: 90, priority: 'high' }),
      t(2, 'Share GPU numbers', rahul, { dueDate: iso(new Date(Date.now() - 86400000)) }),
      t(3, 'Train tokenizer', me, { blockedBy: ['BBBBBBBB-0000-0000-0000-000000000002'] }),
      t(4, 'Reply to Priya', me, { estimateMinutes: 15 }),
    ],
    nextNumber: 5,
  };
}

test('round-trips the data file in the Mac format', () => {
  const s = new Store(sample());
  const out = JSON.parse(serialize(s.data));
  assert.equal(out.tasks.length, 4);
  assert.ok(Array.isArray(out.plans));
  const text = serialize(s.data);
  assert.ok(!/\d{2}:\d{2}:\d{2}\.\d{3}Z/.test(text), 'no milliseconds in dates');
  // Required keys of synthesized Swift Codable types are always present.
  for (const n of out.tasks.flatMap((t) => t.notes)) assert.deepEqual(Object.keys(n).sort(), ['date', 'id', 'text']);
});

test('real data survives a load/save round trip unchanged', { skip: !real }, () => {
  const s = new Store(real);
  const out = JSON.parse(serialize(s.data));
  assert.equal(out.tasks.length, real.tasks.length);
  assert.equal(out.deletedTasks.length, (real.deletedTasks ?? []).length);
  assert.equal(out.meetings.length, real.meetings.length);
  assert.equal(out.nextNumber, real.nextNumber);
  assert.deepEqual(out.plans.map((p) => p.credited), real.plans.map((p) => p.credited), 'credited stays a flat [id, minutes] array');
  // Every task field from the Mac app is kept as-is.
  for (const t of real.tasks) {
    const o = out.tasks.find((x) => x.id === t.id);
    for (const k of Object.keys(t)) assert.deepEqual(o[k], t[k], `${taskKey(t)}.${k}`);
  }
});

test('legacy V1 ownerId becomes owners', () => {
  const s = new Store({ people: [{ id: 'P1', name: 'A', isMe: true }], tasks: [{ number: 1, title: 'x', ownerId: 'P1' }] });
  assert.equal(s.tasks[0].owners[0].personId, 'P1');
});

test('delete, restore and purge', () => {
  const s = new Store(sample());
  const id = s.tasks[1].id;
  s.deleteTask(id);
  assert.equal(s.tasks.length, 3);
  assert.ok(s.data.deletedTasks[0].deletedAt);
  assert.equal(s.openBlockers(s.tasks.find((t) => t.number === 3)).length, 0, 'deleted task no longer blocks');
  s.restoreTask(id);
  assert.equal(s.tasks.length, 4);
  assert.equal(s.openBlockers(s.tasks.find((t) => t.number === 3)).length, 1, 'restore brings the link back');
  s.deleteTask(id);
  s.purgeTasks([id]);
  assert.equal(s.data.deletedTasks.length, 0);
  assert.deepEqual(s.tasks.find((t) => t.number === 3).blockedBy, []);
});

test('views: waiting on others, others open', () => {
  const s = new Store(sample());
  assert.deepEqual(s.waitingOnOthers.map((t) => t.number), [3]);
  assert.deepEqual(s.othersOpen.map((t) => t.number), [2]);
});

test('planner: 9:00 plan with lunch, follow-up and meeting', () => {
  const s = new Store(sample(), { prefs: memoryPrefs() });
  const now = new Date(); now.setHours(9, 0, 0, 0);
  P.ensureTodayPlan(s, now);
  let p = P.getPlan(s, ymd(now));
  const kinds = p.blocks.map((b) => `${b.kind}@${b.start}`);
  assert.ok(kinds.includes('lunch@840'));
  assert.equal(p.blocks.find((b) => b.kind === 'task').start, 600, 'day starts at 10:00');
  assert.ok(p.blocks.some((b) => b.kind === 'followUp' && b.start === 900), 'check-in right after lunch');
  assert.ok(!p.blocks.some((b) => b.taskId === s.tasks[2].id), 'blocked task not scheduled');
  // Add a meeting 10:30–11:30: the 90-minute task is split around it.
  P.updatePlan(s, p.id, (x) => { x.meetings.push({ id: 'M1', title: 'Sync', start: 630, end: 690 }); }, now);
  p = P.getPlan(s, p.id);
  const eval1 = p.blocks.filter((b) => b.taskId === s.tasks[0].id);
  assert.deepEqual(eval1.map((b) => [b.start, b.end, b.part, b.parts]), [[600, 630, 1, 2], [690, 750, 2, 2]]);
  // Serialised plan keeps the Mac format.
  const out = JSON.parse(serialize(s.data));
  assert.ok(Array.isArray(out.plans[0].credited));
});

test('planner: missed tasks carry over to the next morning', () => {
  const s = new Store(sample(), { prefs: memoryPrefs() });
  const day1 = new Date(); day1.setDate(day1.getDate() - 1); day1.setHours(9, 0, 0, 0);
  P.ensureTodayPlan(s, day1);
  const today = new Date(); today.setHours(9, 0, 0, 0);
  P.ensureTodayPlan(s, today);
  const p = P.getPlan(s, ymd(today));
  const first = p.blocks.find((b) => b.kind === 'task');
  assert.ok(first.carriedOver, 'first block is carried over from yesterday');
});

test('planner: re-plan at 10:20 credits the running block', () => {
  const s = new Store(sample(), { prefs: memoryPrefs() });
  const now = new Date(); now.setHours(9, 0, 0, 0);
  P.ensureTodayPlan(s, now);
  const later = new Date(now); later.setHours(10, 20);
  P.replan(s, ymd(now), later);
  const p = P.getPlan(s, ymd(now));
  assert.equal(p.credited[s.tasks[0].id], 20);
  const blocks = p.blocks.filter((b) => b.taskId === s.tasks[0].id);
  assert.deepEqual(blocks.map((b) => [b.start, b.end]), [[600, 690]], 'history + continuation merge into one block');
});

test('agent: tool calls create proposals, review and apply', async () => {
  const s = new Store(sample());
  const script = [
    [{ functionCall: { name: 'search_tasks', args: { query: 'GPU numbers' } } }],
    [{ functionCall: { name: 'add_person', args: { name: 'Priya Nair', evidence: 'Priya joined' } } }],
    [{ functionCall: { name: 'create_task', args: { title: 'Prepare demo slides', owners: [{ name: 'Priya' }, { name: 'me', share_percent: 30 }], estimate_minutes: 60, estimate_reason: 'Ten slides', due_date: '2026-12-10', evidence: 'Priya and I do slides' } } }],
    [{ functionCall: { name: 'create_task', args: { title: 'Share the GPU numbers', owners: [{ name: 'RK' }], estimate_minutes: 10, estimate_reason: 'x', evidence: 'dup' } } }],
    [{ functionCall: { name: 'update_task', args: { task_key: 'T-2', status: 'done', note: 'Shared', evidence: 'Rahul shared numbers' } } },
     { functionCall: { name: 'add_dependency', args: { blocked_task_key: 'T-1', blocking_task_key: 'NEW-1', evidence: 'report needs demo' } } }],
    [{ functionCall: { name: 'finish', args: { summary: 'One new task.' } } }],
  ];
  let i = 0;
  const gemini = { model: 'fake', generate: async (body) => {
    assert.ok(body.tools[0].functionDeclarations.length === 8);
    return { candidates: [{ content: { role: 'model', parts: [{ text: 'thinking', thought: true }, ...script[i++]] } }] };
  } };
  const agent = new MeetingAgent();
  await agent.run({ title: 'Weekly', date: new Date(), text: 'notes', store: s, gemini });
  assert.equal(agent.phase, 'review');
  assert.equal(agent.geminiCalls, 6);
  assert.equal(agent.reasoning.length, 6);
  assert.deepEqual(agent.changes.map((c) => c.kind), ['addPerson', 'createTask', 'updateTask', 'addDependency']);
  assert.ok(agent.log.some((l) => l.isError && /Possible duplicate/.test(l.text)), 'duplicate warning returned to the model');
  const draft = agent.changes[1].draft;
  assert.deepEqual(draft.owners.map((o) => o.name), ['Priya Nair', 'Vaibhav Singh']);
  assert.equal(agent.summary, 'One new task.');

  const n = s.apply(agent.changes.filter((c) => c.accepted), { title: 'Weekly', date: new Date(), text: 'notes', summary: agent.summary, model: 'fake', geminiCalls: 6, reasoning: 'r' });
  assert.equal(n, 4);
  const created = s.tasks.find((t) => t.title === 'Prepare demo slides');
  assert.equal(created.number, 5);
  assert.equal(created.estimateInfo.source, 'meeting_agent');
  assert.equal(created.owners[1].share, 30);
  assert.equal(s.tasks.find((t) => t.number === 2).status, 'done');
  assert.deepEqual(s.tasks.find((t) => t.number === 1).blockedBy, [created.id]);
  assert.equal(s.data.meetings[0].geminiCalls, 6);
});

test('agent: unticking a new task unticks its dependencies', async () => {
  const s = new Store(sample());
  const agent = new MeetingAgent();
  agent.store = s;
  agent.execute('create_task', { title: 'Brand new thing', owners: ['me'], estimate_minutes: 30, estimate_reason: 'r', evidence: 'e' });
  agent.execute('add_dependency', { blocked_task_key: 'T-1', blocking_task_key: 'NEW-1', evidence: 'e' });
  agent.setAccepted(agent.changes[0].id, false);
  assert.equal(agent.changes[1].accepted, false);
});

test('estimate parsing ignores thought parts', async () => {
  const gemini = { model: 'fake', generate: async () => ({ candidates: [{ content: { parts: [{ text: 'hmm {', thought: true }, { text: '{"minutes": 3, "reason": "Quick"}' }] } }] }) };
  const info = await suggestEstimate({ title: 'x', details: '' }, 'me', gemini);
  assert.equal(info.minutes, 5, 'clamped to at least 5');
  assert.equal(info.thoughts, 'hmm {');
});

test('timer: start, pause, +5, stop logs time', () => {
  const s = new Store(sample());
  let t = 1_000_000;
  const storage = new Map();
  const timer = new FocusTimer(s, { storage: { getItem: (k) => storage.get(k) ?? null, setItem: (k, v) => storage.set(k, v), removeItem: (k) => storage.delete(k) }, now: () => t });
  const id = s.tasks[0].id;
  timer.start(id, 25);
  assert.equal(s.task(id).status, 'in_progress');
  t += 60_000;
  timer.pause();
  assert.equal(Math.round(timer.remaining), 24 * 60);
  timer.add(5);
  assert.equal(Math.round(timer.remaining), 29 * 60);
  timer.resume();
  t += 30_000;
  timer.stop();
  assert.equal(Math.round(s.task(id).timeSpent), 90);
  assert.match(s.task(id).notes.at(-1).text, /Stopped timer after 1m/);
  assert.equal(storage.size, 0);
});

test('timer: finishing logs the full time', () => {
  const s = new Store(sample());
  let t = 0, done = null;
  const timer = new FocusTimer(s, { storage: null, now: () => t, onFinish: (f) => { done = f; } });
  timer.start(s.tasks[3].id, 1);
  t += 61_000;
  timer.tick();
  assert.equal(done.seconds, 60);
  assert.equal(s.tasks[3].timeSpent, 60);
  timer.stopTicking();
});

test('filters and sorting', () => {
  const s = new Store(sample());
  const ts = s.tasks;
  assert.deepEqual(ts.filter((t) => matchesQuery(s, t, 'rk')).length, 0, 'aliases are not searched, names are');
  assert.deepEqual(ts.filter((t) => matchesQuery(s, t, 'rahul gpu')).map((t) => t.number), [2]);
  assert.deepEqual(ts.filter((t) => matchesQuery(s, t, 't-4')).map((t) => t.number), [4]);
  assert.deepEqual(ts.filter((t) => matchesDuration(t, 'quick')).map((t) => t.number), [4]);
  assert.deepEqual(ts.filter((t) => matchesDuration(t, 'none')).map((t) => t.number), [2, 3]);
  assert.equal(ts.filter((t) => matchesCreated(t, 'today', new Date('2026-12-01T12:00:00Z'))).length, 4);
  assert.deepEqual(applySort(ts, 'longest').map((t) => t.number), [1, 4, 2, 3]);
  assert.deepEqual(applySort(ts, 'title').map((t) => t.number), [4, 2, 3, 1]);
});

test('real data: today\'s plan builds', { skip: !real }, () => {
  const s = new Store(real, { prefs: memoryPrefs() });
  const now = new Date(); now.setHours(9, 0, 0, 0);
  const p = P.schedule(s, { ...P.getPlan(s, ymd(now)) ?? { id: ymd(now), dayStart: 600, dayEnd: 1080, lunchStart: 840, lunchEnd: 900, meetings: [], blocks: [], overflow: [], manualOrder: [], skipped: [], credited: {}, plannedAt: iso() }, blocks: [], credited: {} }, now);
  assert.ok(p.blocks.length > 0);
  for (let i = 1; i < p.blocks.length; i++) assert.ok(p.blocks[i].start >= p.blocks[i - 1].end, 'no overlaps');
});
