// Search, filter and sort rules for task lists (pure functions, tested in test/core.test.js).
import { priorityRank, taskKey, startOfDay, addDays } from '../model.js';

export const CREATED = [
  { id: 'any', label: 'Any time' },
  { id: 'today', label: 'Today' },
  { id: 'week', label: 'Last 7 days' },
  { id: 'month', label: 'Last 30 days' },
  { id: 'older', label: 'Older than 30 days' },
];
export const DURATION = [
  { id: 'any', label: 'Any length' },
  { id: 'quick', label: 'Up to 30 min' },
  { id: 'short', label: '30 min – 2 h' },
  { id: 'long', label: 'Over 2 h' },
  { id: 'none', label: 'No time set' },
];
export const SORTS = [
  { id: 'standard', label: 'Default order', short: 'Default' },
  { id: 'priority', label: 'Priority (highest first)', short: 'Priority' },
  { id: 'due', label: 'Due date (soonest first)', short: 'Due' },
  { id: 'newest', label: 'Created (newest first)', short: 'Newest' },
  { id: 'oldest', label: 'Created (oldest first)', short: 'Oldest' },
  { id: 'shortest', label: 'Suggested time (shortest first)', short: 'Shortest' },
  { id: 'longest', label: 'Suggested time (longest first)', short: 'Longest' },
  { id: 'title', label: 'Name (A–Z)', short: 'Name' },
];

export function matchesCreated(t, f, now = new Date()) {
  const c = new Date(t.createdAt), today = startOfDay(now);
  switch (f) {
    case 'today': return c >= today;
    case 'week': return c >= addDays(today, -6);
    case 'month': return c >= addDays(today, -29);
    case 'older': return c < addDays(today, -29);
    default: return true;
  }
}
export function matchesDuration(t, f) {
  const m = t.estimateMinutes;
  switch (f) {
    case 'quick': return m != null && m <= 30;
    case 'short': return m != null && m > 30 && m <= 120;
    case 'long': return m != null && m > 120;
    case 'none': return m == null;
    default: return true;
  }
}
export function applySort(tasks, sort) {
  const by = (f) => [...tasks].sort(f);
  const due = (t) => (t.dueDate ? Date.parse(t.dueDate) : Infinity);
  const est = (t, missing) => t.estimateMinutes ?? missing;
  switch (sort) {
    case 'priority': return by((a, b) => priorityRank(b.priority) - priorityRank(a.priority) || due(a) - due(b) || b.number - a.number);
    case 'due': return by((a, b) => due(a) - due(b) || priorityRank(b.priority) - priorityRank(a.priority));
    case 'newest': return by((a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt) || b.number - a.number);
    case 'oldest': return by((a, b) => Date.parse(a.createdAt) - Date.parse(b.createdAt) || a.number - b.number);
    case 'shortest': return by((a, b) => est(a, Infinity) - est(b, Infinity) || a.number - b.number);
    case 'longest': return by((a, b) => est(b, -1) - est(a, -1) || a.number - b.number);
    case 'title': return by((a, b) => a.title.localeCompare(b.title, undefined, { sensitivity: 'base' }));
    default: return tasks;
  }
}
/** All words must match the title, key, details or an owner's name. */
export function matchesQuery(store, t, query) {
  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  if (!words.length) return true;
  const hay = [t.title, taskKey(t), t.details, ...t.owners.map((o) => store.person(o.personId)?.name ?? '')].join(' ').toLowerCase();
  return words.every((w) => hay.includes(w));
}

