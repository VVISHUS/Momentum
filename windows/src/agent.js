// The meeting-notes agent: Gemini with function calling. It reads the notes, calls tools against the
// tracker and stages proposals that the user reviews before anything is saved. Port of Agent.swift.
import { taskKey, isOpen, isOwnedBy, ymd, parseYmd, weekdayYmd, friendly, minutesText, statusLabel, priorityLabel, STATUSES, PRIORITIES, uuid } from './model.js';

export function thoughtsIn(resp) {
  const parts = resp?.candidates?.[0]?.content?.parts ?? [];
  return parts.filter((p) => p.thought === true && typeof p.text === 'string').map((p) => p.text).join('\n').trim();
}

const STATUS_IDS = STATUSES.map((s) => s.id);
const PRIORITY_IDS = PRIORITIES.map((p) => p.id).reverse(); // low … urgent, like the Mac app

const str = (description) => ({ type: 'string', description });
const evidence = str('Short quote or paraphrase from the input that justifies this change.');
const estimate = { type: 'integer', description: 'Suggested focused working time in minutes (5–2400), e.g. 30 or 90.' };
const estimateReason = str("One short sentence explaining the estimate_minutes, e.g. 'Small config change plus a quick test run'.");
const owners = {
  type: 'array',
  description: 'Everyone responsible for the task, primary owner first.',
  items: {
    type: 'object',
    properties: {
      name: str('Person\'s name. Must be a known person or one added with add_person.'),
      share_percent: { type: 'integer', description: "This person's share of the work, 0–100. Only if the split is stated or clearly implied." },
      responsibility: str("This person's part of the work, e.g. 'backend API' or 'review'. Optional."),
    },
    required: ['name'],
  },
};

export const TOOL_DECLARATIONS = [
  {
    name: 'search_tasks',
    description: 'Search tracked tasks (including ones proposed in this session). With no query, lists open tasks. Use this before creating tasks to avoid duplicates.',
    parameters: { type: 'object', properties: {
      query: str('Keywords to match against title and details. Any keyword may match.'),
      owner: str('Only tasks where this person is one of the owners.'),
      include_closed: { type: 'boolean', description: 'Also include done/cancelled tasks.' },
    } },
  },
  {
    name: 'get_task',
    description: 'Get full details of one task, including owners, notes history and dependencies.',
    parameters: { type: 'object', properties: { task_key: str('Task key, e.g. T-12 or NEW-1.') }, required: ['task_key'] },
  },
  {
    name: 'create_task',
    description: 'Propose a new task. Returns its temporary key (NEW-n).',
    parameters: { type: 'object', properties: {
      title: str("Short imperative title, e.g. 'Share eval results with Priya'."),
      owners,
      details: str('Optional context: what exactly needs doing, acceptance criteria, links.'),
      status: { type: 'string', enum: STATUS_IDS, description: 'Defaults to todo.' },
      priority: { type: 'string', enum: PRIORITY_IDS, description: 'Defaults to medium.' },
      due_date: str('Deadline as YYYY-MM-DD, only if one was mentioned.'),
      estimate_minutes: estimate,
      estimate_reason: estimateReason,
      evidence,
      confirmed_not_duplicate: { type: 'boolean', description: 'Set true if you were warned about similar tasks and checked that this is genuinely different work.' },
    }, required: ['title', 'owners', 'estimate_minutes', 'estimate_reason', 'evidence'] },
  },
  {
    name: 'update_task',
    description: 'Propose changes to an existing task. Only pass the fields that change.',
    parameters: { type: 'object', properties: {
      task_key: str('Task key, e.g. T-12 (or NEW-n to amend a task proposed in this session).'),
      title: str('New title.'),
      details: str('New details (replaces existing details).'),
      owners: { ...owners, description: 'The complete new owner list (replaces the current owners). Include existing owners you want to keep.' },
      status: { type: 'string', enum: STATUS_IDS },
      priority: { type: 'string', enum: PRIORITY_IDS },
      due_date: str("New deadline YYYY-MM-DD, or 'none' to clear it."),
      estimate_minutes: estimate,
      estimate_reason: estimateReason,
      note: str("One-line progress note to add to the task's history, e.g. 'Draft shared, waiting for review'."),
      evidence,
    }, required: ['task_key', 'evidence'] },
  },
  {
    name: 'add_dependency',
    description: 'Record that one task is blocked until another task is done.',
    parameters: { type: 'object', properties: {
      blocked_task_key: str('The task that is waiting.'),
      blocking_task_key: str('The task that must be finished first.'),
      evidence,
    }, required: ['blocked_task_key', 'blocking_task_key', 'evidence'] },
  },
  {
    name: 'remove_dependency',
    description: 'Remove a dependency that is no longer true (not needed when the blocking task is simply done).',
    parameters: { type: 'object', properties: {
      blocked_task_key: str('The task that was waiting.'),
      blocking_task_key: str('The task it was waiting on.'),
      evidence,
    }, required: ['blocked_task_key', 'blocking_task_key', 'evidence'] },
  },
  {
    name: 'add_person',
    description: 'Add a new team member so tasks can be assigned to them.',
    parameters: { type: 'object', properties: {
      name: str('Full or commonly used name.'),
      aliases: { type: 'array', items: { type: 'string' }, description: 'Nicknames or alternate spellings.' },
      evidence,
    }, required: ['name', 'evidence'] },
  },
  {
    name: 'finish',
    description: 'Call once all changes are proposed.',
    parameters: { type: 'object', properties: { summary: str('2–5 line summary for the user.') }, required: ['summary'] },
  },
];

const tokens = (s) => new Set(String(s).toLowerCase().split(/[^\p{L}\p{N}]+/u).filter((w) => [...w].length > 2));
const intersect = (a, b) => [...a].filter((x) => b.has(x)).length;
const ownerLabel = (o) => `${o.name}${o.share != null ? ` ${o.share}%` : ''}${o.responsibility ? ` (${o.responsibility})` : ''}`;

export class MeetingAgent {
  constructor(onChange = () => {}) {
    this.onChange = onChange;
    this.maxSteps = 30;
    this.reset();
  }

  reset() {
    this.phase = 'idle'; // idle | running | review | failed
    this.error = '';
    this.log = [];
    this.changes = [];
    this.summary = '';
    this.step = 0;
    this.reasoning = [];
    this.model = '';
    this.geminiCalls = 0;
    this.newCounter = 0;
    this.cancelled = false;
  }

  trace(icon, text, isError = false) { this.log.push({ id: uuid(), icon, text, isError }); this.onChange(); }
  cancel() { this.cancelled = true; if (this.phase === 'running') { this.phase = 'failed'; this.error = 'Cancelled.'; this.onChange(); } }

  /** images: [{ name, base64 }] JPEGs. gemini: { model, generate(body, feature) }. */
  async run({ title, date, text, images = [], store, gemini }) {
    this.reset();
    this.store = store;
    this.phase = 'running';
    this.model = gemini.model;
    this.trace('✨', `Using ${gemini.model}`);
    if (images.length) this.trace('🖼', `Sending ${images.length} image${images.length === 1 ? '' : 's'} with the notes`);

    const notes = text.trim();
    const userText = `Meeting: ${title || '(untitled)'}
Meeting date: ${weekdayYmd(date)}
Attached images: ${images.length ? `${images.length} (after the notes)` : 'none'}

--- NOTES / TRANSCRIPT START ---
${notes || '(no text — read the attached images)'}
--- NOTES / TRANSCRIPT END ---`;
    const parts = [{ text: userText }];
    images.forEach((img, i) => {
      parts.push({ text: `Image ${i + 1}: ${img.name}` });
      parts.push({ inlineData: { mimeType: 'image/jpeg', data: img.base64 } });
    });
    const contents = [{ role: 'user', parts }];

    try {
      let finished = false;
      while (!finished) {
        if (this.cancelled) return;
        this.step++;
        if (this.step > this.maxSteps) {
          this.trace('⚠️', `Stopped after ${this.maxSteps} steps. Review what was proposed so far.`, true);
          break;
        }
        this.onChange();
        const body = {
          systemInstruction: { parts: [{ text: this.systemPrompt(date) }] },
          contents,
          tools: [{ functionDeclarations: TOOL_DECLARATIONS }],
          toolConfig: { functionCallingConfig: { mode: 'AUTO' } },
          generationConfig: { thinkingConfig: { includeThoughts: true } },
        };
        const response = await gemini.generate(body, 'meeting_agent');
        if (this.cancelled) return;
        this.geminiCalls++;
        const thought = thoughtsIn(response);
        if (thought) this.reasoning.push(`Step ${this.step}: ${thought}`);

        const candidate = response?.candidates?.[0];
        if (!candidate) {
          const reason = response?.promptFeedback?.blockReason;
          throw new Error(`Gemini returned no answer${reason ? ` (blocked: ${reason})` : ''}.`);
        }
        const content = { ...(candidate.content ?? {}) };
        const rParts = content.parts ?? [];
        if (!rParts.length) throw new Error(`Gemini stopped without a reply (finishReason: ${candidate.finishReason ?? 'unknown'}).`);
        content.role = 'model';
        contents.push(content); // echoed back verbatim, incl. thought signatures

        const calls = rParts.filter((p) => p.functionCall).map((p) => p.functionCall);
        const texts = rParts.filter((p) => p.thought !== true && typeof p.text === 'string' && p.text.trim()).map((p) => p.text);
        if (!calls.length) {
          if (!this.summary) this.summary = texts.join('\n');
          break;
        }
        const responseParts = [];
        for (const call of calls) {
          const name = call.name ?? '';
          const result = this.execute(name, call.args ?? {});
          const fr = { name, response: result };
          if (call.id) fr.id = call.id;
          responseParts.push({ functionResponse: fr });
          if (name === 'finish') finished = true;
        }
        contents.push({ role: 'user', parts: responseParts });
      }
      this.trace('✅', `Done — ${this.changes.length} proposed change${this.changes.length === 1 ? '' : 's'}.`);
      this.phase = 'review';
    } catch (e) {
      if (this.cancelled) return;
      this.trace('⛔', e.message, true);
      if (this.changes.length) this.phase = 'review';
      else { this.phase = 'failed'; this.error = e.message; }
    }
    this.onChange();
  }

  systemPrompt(meetingDate) {
    const s = this.store;
    const meName = s.me?.name ?? 'the user';
    const team = s.people.map((p) => {
      let line = `- ${p.name}`;
      if (p.aliases.length) line += ` (also called: ${p.aliases.join(', ')})`;
      if (p.isMe) line += '  ← this is the user';
      return line;
    }).join('\n');
    return `You are Momentum, an agent that keeps a personal task tracker up to date from meeting notes. The tracker belongs to ${meName} ("the user"). You work by calling tools; your changes are staged as proposals that the user reviews before they are saved, so be precise rather than exhaustive.

Today is ${weekdayYmd(new Date())}. The meeting took place on ${weekdayYmd(meetingDate)}.

Known people:
${team}

The tracker currently has ${s.allOpen.length} open task(s). Task keys look like T-12; tasks you create in this session get temporary keys like NEW-1, which you can use in later tool calls.

The input is usually meeting minutes, a meeting summary, or a raw transcript (possibly in English, Hindi or Hinglish, with misspelled speaker names). It may include images — whiteboard photos, screenshots of notes, chats, slides or task boards. Read images as part of the notes: extract action items, owners, dates and dependencies from them just like from text. The input may also be a direct instruction from the user such as "mark the tokenizer task done". Work like this:

1. Read all text and images and identify every concrete action item, status update, ownership change, deadline and dependency ("X is waiting on Y", "can't start until", "blocked on", "need … from …", "once … is done").
2. Before creating a task, call search_tasks with a few distinctive keywords to check whether it already exists, possibly worded differently. If it does, use update_task instead.
3. Every task needs at least one owner. Use the user's name for work the user committed to or was asked to do. When several people share one piece of work, list all of them as owners with a responsibility describing each person's part (e.g. "backend API", "reviews"). Give share_percent only when the split is stated or clearly implied (e.g. "split equally", "Rahul does most of it"); shares must not add up to more than 100. If a piece of work has clearly separate deliverables with separate deadlines, prefer separate tasks over one shared task. If an owner isn't a known person and is clearly a new person, call add_person first. Map misspellings and nicknames to known people when it is clearly the same person.
4. Model blockers as dependencies: add_dependency(blocked_task_key, blocking_task_key). If person A is waiting on person B for something, there must be a task owned by B for that something (create it if missing), and A's task is blocked by it. Pay special attention to anything the user is waiting on and anyone who is waiting on the user — those are the most important things to capture.
5. Update statuses when the input says work was finished (done), started (in_progress) or dropped (cancelled). When a blocker is resolved, mark the blocking task done.
6. Convert relative deadlines ("by Friday", "next week", "EOD") into YYYY-MM-DD based on the meeting date. Do not invent deadlines that weren't mentioned.
7. Only track real commitments. Skip brainstorming, vague ideas and FYIs.
8. Give every new task estimate_minutes: a realistic estimate of focused working time the owner needs (e.g. 15 for a quick reply, 30–60 for a small change, 120–240 for a larger piece of work). The user starts a countdown timer from it, so estimate the hands-on effort, not the calendar time until the deadline. Always add estimate_reason: one short sentence on why that much time.
9. Give every change a short evidence quote or paraphrase from the input (for images, say which image).
10. If a tool returns an error, fix the call and retry.
11. When everything is captured, call finish with a short summary for the user (2–5 lines): what's new for them, who is waiting on them, and what they are waiting on.`;
  }

  // ------------------------------------------------------------ Tool execution

  execute(name, args) {
    let result;
    switch (name) {
      case 'search_tasks': result = this.searchTasks(args); break;
      case 'get_task': result = this.getTask(args); break;
      case 'create_task': result = this.createTask(args); break;
      case 'update_task': result = this.updateTask(args); break;
      case 'add_dependency': result = this.dependency(args, true); break;
      case 'remove_dependency': result = this.dependency(args, false); break;
      case 'add_person': result = this.addPerson(args); break;
      case 'finish': this.summary = typeof args.summary === 'string' ? args.summary : ''; result = { ok: true }; break;
      default: result = { error: `Unknown tool ${name}.` };
    }
    if (result.error) this.trace('↩️', `${name}: ${result.error}`, true);
    return result;
  }

  string(args, key) {
    const v = args[key];
    if (typeof v !== 'string') return null;
    const t = v.trim();
    return t || null;
  }

  get pendingPeople() { return this.changes.filter((c) => c.kind === 'addPerson').map((c) => c.name); }
  draft(tempKey) { return this.changes.find((c) => c.kind === 'createTask' && c.tempKey === tempKey); }

  /** Task ref: an existing task's id, or a temp key "NEW-n". */
  resolveRef(raw) {
    if (!raw) return null;
    const key = raw.toUpperCase().trim();
    if (key.startsWith('NEW-')) return this.draft(key) ? key : null;
    const t = this.store.taskByKey(key) ?? (/^\d+$/.test(key) ? this.store.taskByKey(`T-${key}`) : null);
    return t ? t.id : null;
  }
  keyFor(ref) { return ref.startsWith('NEW-') ? ref : (this.store.task(ref) ? taskKey(this.store.task(ref)) : '?'); }

  resolvePerson(raw) {
    const p = this.store.findPerson(raw);
    if (p) return p.name;
    const q = raw.toLowerCase();
    return this.pendingPeople.find((n) => n.toLowerCase() === q || n.toLowerCase().split(' ')[0] === q) ?? null;
  }
  unknownPersonError(raw) {
    return { error: `Unknown person '${raw}'. Use one of: ${[...this.store.people.map((p) => p.name), ...this.pendingPeople].join(', ')}, or call add_person first.` };
  }

  parseOwners(args) {
    const raw = args.owners;
    if (raw === undefined || raw === null) return { owners: null };
    let items = [];
    if (Array.isArray(raw)) items = raw.map((x) => (typeof x === 'string' ? { name: x } : x)).filter((x) => x && typeof x === 'object');
    else if (typeof raw === 'string') items = [{ name: raw }];
    if (!items.length) return { error: { error: 'owners must be a non-empty list of {name, share_percent?, responsibility?}.' } };
    const out = [];
    for (const item of items) {
      const rawName = typeof item.name === 'string' ? item.name.trim() : '';
      if (!rawName) return { error: { error: 'Every owner needs a name.' } };
      const name = this.resolvePerson(rawName);
      if (!name) return { error: this.unknownPersonError(rawName) };
      if (out.some((o) => o.name === name)) continue;
      let share = null;
      if (typeof item.share_percent === 'number') share = Math.trunc(item.share_percent);
      else if (typeof item.share_percent === 'string') { const n = parseInt(item.share_percent.replace('%', ''), 10); share = Number.isNaN(n) ? null : n; }
      if (share != null && (share < 0 || share > 100)) return { error: { error: `share_percent for ${name} must be between 0 and 100.` } };
      const o = { name, responsibility: typeof item.responsibility === 'string' ? item.responsibility.trim() : '' };
      if (share != null) o.share = share;
      out.push(o);
    }
    const total = out.reduce((a, o) => a + (o.share ?? 0), 0);
    if (total > 100) return { error: { error: `Owner shares add up to ${total}%, which is more than 100%.` } };
    return { owners: out };
  }

  ownersPayload(list) {
    return list.map((o) => {
      const d = { name: o.name };
      if (o.share != null) d.share_percent = o.share;
      if (o.responsibility) d.responsibility = o.responsibility;
      return d;
    });
  }
  taskOwners(t) {
    return t.owners.map((o) => ({ ...o, name: this.store.person(o.personId)?.name })).filter((o) => o.name);
  }

  dict(t, full) {
    const s = this.store;
    const d = { key: taskKey(t), title: t.title, owners: this.ownersPayload(this.taskOwners(t)), status: t.status, priority: t.priority };
    if (t.dueDate) d.due_date = ymd(t.dueDate);
    if (t.estimateMinutes != null) d.estimate_minutes = t.estimateMinutes;
    if (t.estimateInfo?.reason) d.estimate_reason = t.estimateInfo.reason;
    const blockers = t.blockedBy.map((id) => s.task(id)).filter(Boolean);
    if (blockers.length) d.blocked_by = blockers.map((b) => `${taskKey(b)} (${s.ownerName(b)}, ${b.status})`);
    const dependents = s.tasks.filter((x) => x.blockedBy.includes(t.id));
    if (dependents.length) d.blocking = dependents.map((x) => `${taskKey(x)} (${s.ownerName(x)})`);
    if (t.details) d.details = full ? t.details : t.details.slice(0, 200);
    if (full) d.history = t.notes.slice(-10).map((n) => `${ymd(n.date)}: ${n.text}`);
    if (this.changes.some((c) => c.kind === 'updateTask' && c.taskId === t.id)) d.has_proposed_updates_this_session = true;
    return d;
  }
  draftDict(c) {
    const d = c.draft;
    const out = { key: c.tempKey, title: d.title, owners: this.ownersPayload(d.owners), status: d.status, priority: d.priority, proposed_this_session: true };
    if (d.due) out.due_date = ymd(d.due);
    if (d.estimateMinutes != null) out.estimate_minutes = d.estimateMinutes;
    if (d.estimateReason) out.estimate_reason = d.estimateReason;
    if (d.details) out.details = d.details;
    return out;
  }

  searchTasks(args) {
    const query = this.string(args, 'query');
    const includeClosed = args.include_closed === true;
    let ownerFilter = null;
    const o = this.string(args, 'owner');
    if (o) {
      ownerFilter = this.resolvePerson(o);
      if (!ownerFilter) return this.unknownPersonError(o);
    }
    const ownerId = ownerFilter ? this.store.findPerson(ownerFilter)?.id : null;
    const q = query ? tokens(query) : new Set();
    const scored = [];
    for (const t of this.store.tasks) {
      if (!includeClosed && !isOpen(t.status)) continue;
      if (ownerFilter && !isOwnedBy(t, ownerId)) continue;
      let score = 1;
      if (q.size) {
        score = intersect(q, tokens(`${t.title} ${t.details} ${taskKey(t)}`));
        if (taskKey(t) === query.toUpperCase()) score += 10;
        if (!score) continue;
      }
      scored.push([score, this.dict(t, false)]);
    }
    for (const c of this.changes) {
      if (c.kind !== 'createTask') continue;
      if (ownerFilter && !c.draft.owners.some((x) => x.name === ownerFilter)) continue;
      let score = 1;
      if (q.size) { score = intersect(q, tokens(`${c.draft.title} ${c.draft.details}`)); if (!score) continue; }
      scored.push([score, this.draftDict(c)]);
    }
    const results = scored.sort((a, b) => b[0] - a[0]).slice(0, 40).map((x) => x[1]);
    this.trace('🔍', `Searched “${query ?? 'all open'}”${ownerFilter ? ` for ${ownerFilter}` : ''} → ${results.length} result${results.length === 1 ? '' : 's'}`);
    return { count: results.length, tasks: results };
  }

  getTask(args) {
    const ref = this.resolveRef(this.string(args, 'task_key'));
    if (!ref) return { error: `No task with key '${this.string(args, 'task_key') ?? ''}'. Use search_tasks to find the right key.` };
    if (ref.startsWith('NEW-')) return this.draftDict(this.draft(ref));
    const t = this.store.task(ref);
    if (!t) return { error: 'Task not found.' };
    this.trace('📄', `Read ${taskKey(t)} “${t.title}”`);
    return this.dict(t, true);
  }

  similarOpenTasks(title) {
    const a = tokens(title);
    if (!a.size) return [];
    const similar = (other) => { const b = tokens(other); return intersect(a, b) / Math.max(1, Math.min(a.size, b.size)) >= 0.6; };
    const out = this.store.tasks.filter((t) => isOpen(t.status) && similar(t.title)).map((t) => `${taskKey(t)}: ${t.title} (${this.store.ownerName(t)})`);
    for (const c of this.changes) {
      if (c.kind === 'createTask' && similar(c.draft.title)) out.push(`${c.tempKey}: ${c.draft.title} (${c.draft.owners.map((o) => o.name).join(', ')})`);
    }
    return out;
  }

  parseEnum(args, key, values) {
    const s = this.string(args, key);
    if (!s) return {};
    const v = s.toLowerCase();
    if (!values.includes(v)) return { error: `Invalid ${key} '${s}'. Use one of: ${values.join(', ')}.` };
    return { value: v };
  }
  parseEstimate(args) {
    const raw = args.estimate_minutes;
    if (raw === undefined || raw === null) return {};
    let m = null;
    if (typeof raw === 'number') m = Math.round(raw);
    else if (typeof raw === 'string') { const digits = raw.replace(/\D/g, ''); m = digits ? parseInt(digits, 10) : null; }
    if (m == null || m < 1 || m > 2400) return { error: 'estimate_minutes must be a whole number of minutes between 1 and 2400.' };
    return { value: Math.max(5, m) };
  }

  createTask(args) {
    const title = this.string(args, 'title');
    if (!title) return { error: 'title is required.' };
    const ownerArgs = { ...args };
    if (ownerArgs.owners == null && this.string(args, 'owner')) ownerArgs.owners = this.string(args, 'owner');
    const po = this.parseOwners(ownerArgs);
    if (po.error) return po.error;
    if (!po.owners?.length) return { error: 'owners is required (at least one person).' };
    let due = null;
    const dueRaw = this.string(args, 'due_date');
    if (dueRaw) { due = parseYmd(dueRaw); if (!due) return { error: 'due_date must be YYYY-MM-DD.' }; }
    const ps = this.parseEnum(args, 'status', STATUS_IDS); if (ps.error) return { error: ps.error };
    const pp = this.parseEnum(args, 'priority', PRIORITY_IDS); if (pp.error) return { error: pp.error };
    const pe = this.parseEstimate(args); if (pe.error) return { error: pe.error };

    const similar = this.similarOpenTasks(title);
    if (similar.length && args.confirmed_not_duplicate !== true) {
      return {
        error: 'Possible duplicate. Similar tasks already exist; update one of them instead, or call create_task again with confirmed_not_duplicate=true if this is genuinely different work.',
        similar_tasks: similar,
      };
    }
    this.newCounter++;
    const key = `NEW-${this.newCounter}`;
    const draft = {
      title, details: this.string(args, 'details') ?? '', owners: po.owners, status: ps.value ?? 'todo', priority: pp.value ?? 'medium',
      due, estimateMinutes: pe.value ?? null, estimateReason: this.string(args, 'estimate_reason') ?? '',
    };
    this.changes.push({ id: uuid(), kind: 'createTask', tempKey: key, draft, evidence: this.string(args, 'evidence') ?? '', accepted: true });
    this.trace('➕', `Proposed ${key} “${title}” → ${po.owners.map(ownerLabel).join(', ')}`);
    return { created: key };
  }

  updateTask(args) {
    const ref = this.resolveRef(this.string(args, 'task_key'));
    if (!ref) return { error: `No task with key '${this.string(args, 'task_key') ?? ''}'. Use search_tasks to find the right key.` };
    const patch = {};
    for (const k of ['title', 'details', 'note']) { const v = this.string(args, k); if (v != null) patch[k] = v; }
    const ownerArgs = { ...args };
    if (ownerArgs.owners == null && this.string(args, 'owner')) ownerArgs.owners = this.string(args, 'owner');
    const po = this.parseOwners(ownerArgs);
    if (po.error) return po.error;
    if (po.owners) patch.owners = po.owners;
    const ps = this.parseEnum(args, 'status', STATUS_IDS); if (ps.error) return { error: ps.error };
    if (ps.value) patch.status = ps.value;
    const pp = this.parseEnum(args, 'priority', PRIORITY_IDS); if (pp.error) return { error: pp.error };
    if (pp.value) patch.priority = pp.value;
    const dueRaw = this.string(args, 'due_date');
    if (dueRaw) {
      if (dueRaw.toLowerCase() === 'none') patch.clearDue = true;
      else { const d = parseYmd(dueRaw); if (!d) return { error: "due_date must be YYYY-MM-DD or 'none'." }; patch.due = d; }
    }
    const pe = this.parseEstimate(args); if (pe.error) return { error: pe.error };
    if (pe.value != null) { patch.estimateMinutes = pe.value; patch.estimateReason = this.string(args, 'estimate_reason') ?? ''; }
    if (!Object.keys(patch).length) return { error: 'Nothing to update — pass at least one field to change.' };
    const evidenceText = this.string(args, 'evidence') ?? '';

    if (ref.startsWith('NEW-')) {
      const c = this.draft(ref);
      if (!c) return { error: 'Task not found.' };
      const d = c.draft;
      if (patch.title != null) d.title = patch.title;
      if (patch.details != null) d.details = patch.details;
      if (patch.owners) d.owners = patch.owners;
      if (patch.status) d.status = patch.status;
      if (patch.priority) d.priority = patch.priority;
      if (patch.clearDue) d.due = null; else if (patch.due) d.due = patch.due;
      if (patch.estimateMinutes != null) { d.estimateMinutes = patch.estimateMinutes; d.estimateReason = patch.estimateReason; }
      this.trace('✏️', `Amended ${ref}`);
      return { updated: ref };
    }
    const t = this.store.task(ref);
    if (!t) return { error: 'Task not found.' };
    this.changes.push({ id: uuid(), kind: 'updateTask', taskId: ref, patch, evidence: evidenceText, accepted: true });
    this.trace('✏️', `Proposed update to ${taskKey(t)} “${t.title}”`);
    return { updated: taskKey(t) };
  }

  dependency(args, add) {
    const blocked = this.resolveRef(this.string(args, 'blocked_task_key'));
    if (!blocked) return { error: `Unknown blocked_task_key '${this.string(args, 'blocked_task_key') ?? ''}'.` };
    const blocking = this.resolveRef(this.string(args, 'blocking_task_key'));
    if (!blocking) return { error: `Unknown blocking_task_key '${this.string(args, 'blocking_task_key') ?? ''}'.` };
    if (blocked === blocking) return { error: "A task can't block itself." };
    let alreadyLinked = false;
    if (!blocked.startsWith('NEW-') && !blocking.startsWith('NEW-')) alreadyLinked = !!this.store.task(blocked)?.blockedBy.includes(blocking);
    const isStaged = (c) => c.kind === 'addDependency' && c.blocked === blocked && c.blocking === blocking;
    const staged = this.changes.some(isStaged);
    const ev = this.string(args, 'evidence') ?? '';
    const a = this.keyFor(blocked), b = this.keyFor(blocking);
    if (add) {
      if (alreadyLinked || staged) return { ok: true, note: `${a} is already blocked by ${b}.` };
      this.changes.push({ id: uuid(), kind: 'addDependency', blocked, blocking, evidence: ev, accepted: true });
      this.trace('🔗', `Proposed: ${a} blocked by ${b}`);
    } else {
      if (staged) { this.changes = this.changes.filter((c) => !isStaged(c)); return { ok: true }; }
      if (!alreadyLinked) return { error: `${a} is not blocked by ${b}.` };
      this.changes.push({ id: uuid(), kind: 'removeDependency', blocked, blocking, evidence: ev, accepted: true });
      this.trace('✂️', `Proposed: unlink ${a} from ${b}`);
    }
    return { ok: true };
  }

  addPerson(args) {
    const name = this.string(args, 'name');
    if (!name) return { error: 'name is required.' };
    const existing = this.store.findPerson(name);
    if (existing) return { error: `Already known as '${existing.name}'. Use that name.` };
    if (this.pendingPeople.some((n) => n.toLowerCase() === name.toLowerCase())) return { ok: true };
    const aliases = (Array.isArray(args.aliases) ? args.aliases : []).filter((x) => typeof x === 'string').map((x) => x.trim()).filter(Boolean);
    this.changes.push({ id: uuid(), kind: 'addPerson', name, aliases, evidence: this.string(args, 'evidence') ?? '', accepted: true });
    this.trace('👤', `Proposed new person: ${name}`);
    return { ok: true, name };
  }

  // ------------------------------------------------------------ Review

  /** Unticking a new task also unticks dependencies that use it. */
  setAccepted(id, value) {
    const c = this.changes.find((x) => x.id === id);
    if (!c) return;
    c.accepted = value;
    if (!value && c.kind === 'createTask') {
      for (const x of this.changes) {
        if ((x.kind === 'addDependency' || x.kind === 'removeDependency') && (x.blocked === c.tempKey || x.blocking === c.tempKey)) x.accepted = false;
      }
    }
    this.onChange();
  }

  label(ref) {
    if (ref.startsWith('NEW-')) {
      const c = this.draft(ref);
      return c ? `${ref} “${c.draft.title}” (${c.draft.owners.map((o) => o.name).join(', ')})` : ref;
    }
    const t = this.store.task(ref);
    return t ? `${taskKey(t)} “${t.title}” (${this.store.ownerName(t)})` : '?';
  }

  describe(c) {
    switch (c.kind) {
      case 'addPerson':
        return { icon: '👤', title: `Add person: ${c.name}`, detail: c.aliases.length ? `Aliases: ${c.aliases.join(', ')}` : '' };
      case 'createTask': {
        const d = c.draft;
        const bits = [`${d.owners.length > 1 ? 'Owners' : 'Owner'}: ${d.owners.map(ownerLabel).join(', ')}`, priorityLabel(d.priority)];
        if (d.status !== 'todo') bits.push(statusLabel(d.status));
        if (d.due) bits.push(`Due ${friendly(d.due)}`);
        if (d.estimateMinutes != null) bits.push(`~${minutesText(d.estimateMinutes)}`);
        return { icon: '➕', title: `${c.tempKey}  ${d.title}`, detail: bits.join(' · ') };
      }
      case 'updateTask': {
        const t = this.store.task(c.taskId), p = c.patch, bits = [];
        if (p.status) bits.push(`Status → ${statusLabel(p.status)}`);
        if (p.owners) bits.push(`Owners → ${p.owners.map(ownerLabel).join(', ')}`);
        if (p.priority) bits.push(`Priority → ${priorityLabel(p.priority)}`);
        if (p.clearDue) bits.push('Clear due date'); else if (p.due) bits.push(`Due → ${friendly(p.due)}`);
        if (p.estimateMinutes != null) bits.push(`Time → ~${minutesText(p.estimateMinutes)}`);
        if (p.title) bits.push(`Rename → “${p.title}”`);
        if (p.details != null) bits.push('New details');
        if (p.note) bits.push(`Note: ${p.note}`);
        return { icon: '✏️', title: `${t ? taskKey(t) : '?'}  ${t?.title ?? 'Unknown task'}`, detail: bits.join(' · ') };
      }
      case 'addDependency': return { icon: '🔗', title: `${this.label(c.blocked)} is blocked by ${this.label(c.blocking)}`, detail: '' };
      case 'removeDependency': return { icon: '✂️', title: `${this.label(c.blocked)} no longer blocked by ${this.label(c.blocking)}`, detail: '' };
      default: return { icon: '?', title: c.kind, detail: '' };
    }
  }
}

/** Asks Gemini for a focused-work estimate: { minutes, reason, thoughts, source, model, date }. */
export async function suggestEstimate(task, owners, gemini) {
  const prompt = `Estimate the focused, hands-on working time needed to complete this task (not calendar time). Reply as JSON: {"minutes": <integer 5-2400>, "reason": "<one short sentence>"}.

Task: ${task.title}
Owners: ${owners}
Details: ${task.details || '(none)'}`;
  const body = {
    contents: [{ role: 'user', parts: [{ text: prompt }] }],
    generationConfig: { responseMimeType: 'application/json', thinkingConfig: { includeThoughts: true } },
  };
  const resp = await gemini.generate(body, 'time_estimate');
  const parts = resp?.candidates?.[0]?.content?.parts ?? [];
  const text = parts.filter((p) => p.thought !== true && typeof p.text === 'string').map((p) => p.text).join('');
  let obj;
  try { obj = JSON.parse(text); } catch { obj = null; }
  const n = obj && typeof obj.minutes === 'number' ? Math.trunc(obj.minutes) : 0;
  if (n <= 0) throw new Error("Gemini didn't return an estimate. Try again or set the time yourself.");
  return {
    minutes: Math.min(2400, Math.max(5, n)), reason: typeof obj.reason === 'string' ? obj.reason : '',
    thoughts: thoughtsIn(resp), source: 'estimate_button', model: gemini.model, date: new Date().toISOString().replace(/\.\d{3}Z$/, 'Z'),
  };
}
