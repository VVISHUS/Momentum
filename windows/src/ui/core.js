// Shared UI pieces: Preact + htm (no build step), app context, modal, confirm dialogs.
export { html, render, useState, useEffect, useRef, useMemo, useCallback, createContext, useContext } from '../../node_modules/htm/preact/standalone.module.js';
import { html, createContext, useContext, useEffect } from '../../node_modules/htm/preact/standalone.module.js';
import { priorityLabel, statusLabel } from '../model.js';

export const AppCtx = createContext(null);
export const useApp = () => useContext(AppCtx);

export const cx = (...xs) => xs.filter(Boolean).join(' ');

export function Modal({ title, subtitle, icon, onClose, width = 720, children, footer }) {
  useEffect(() => {
    const onKey = (e) => { if (e.key === 'Escape') onClose?.(); };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [onClose]);
  return html`
    <div class="overlay" onMouseDown=${(e) => { if (e.target === e.currentTarget) onClose?.(); }}>
      <div class="modal" style=${{ width: `min(${width}px, calc(100vw - 32px))` }} role="dialog" aria-modal="true">
        <div class="modal-head">
          ${icon && html`<span class="modal-icon">${icon}</span>`}
          <div class="grow"><div class="modal-title">${title}</div>${subtitle && html`<div class="muted small">${subtitle}</div>`}</div>
          <button class="icon-btn" title="Close" onClick=${onClose}>✕</button>
        </div>
        <div class="modal-body">${children}</div>
        ${footer && html`<div class="modal-foot">${footer}</div>`}
      </div>
    </div>`;
}

/** Two-step confirmation: the prompt, then "Are you sure?". */
export function DoubleConfirm({ prompt, onDone }) {
  const [step, setStep] = [prompt.step ?? 1, (s) => onDone({ ...prompt, step: s })];
  const first = step === 1;
  return html`
    <${Modal} title=${first ? prompt.title : prompt.confirmTitle} icon="⚠️" width=${460} onClose=${() => onDone(null)}
      footer=${html`
        <button onClick=${() => onDone(null)}>Cancel</button>
        <button class="danger" autofocus onClick=${() => { if (first) setStep(2); else { prompt.action(); onDone(null); } }}>
          ${first ? prompt.button : prompt.confirmButton}
        </button>`}>
      <p>${first ? prompt.message : prompt.confirmMessage}</p>
    <//>`;
}

export function moveToDeletedPrompt(t, action) {
  return {
    title: `Delete T-${t.number} “${t.title}”?`,
    message: 'The task moves to Recently Deleted, where you can restore it.',
    button: 'Delete…',
    confirmTitle: 'Are you sure?',
    confirmMessage: `T-${t.number} will disappear from all lists and stop counting as a blocker.`,
    confirmButton: 'Yes, Delete',
    action,
  };
}

export function purgePrompt(tasks, action) {
  const what = tasks.length === 1 ? `T-${tasks[0].number} “${tasks[0].title}”` : `${tasks.length} tasks`;
  return {
    title: `Permanently delete ${what}?`,
    message: "This can't be undone.",
    button: 'Delete Permanently…',
    confirmTitle: 'Delete forever?',
    confirmMessage: `${what[0].toUpperCase() + what.slice(1)} and ${tasks.length === 1 ? 'its' : 'their'} history will be erased.`,
    confirmButton: 'Delete Forever',
    action,
  };
}

export const PriorityBadge = ({ p }) => html`<span class=${`badge pri-${p}`}>${priorityLabel(p)}</span>`;
export const StatusBadge = ({ s }) => html`<span class=${`badge st-${s}`}>${statusLabel(s)}</span>`;

export function Empty({ icon = '📭', title, message, children }) {
  return html`<div class="empty"><div class="empty-icon">${icon}</div><div class="empty-title">${title}</div>${message && html`<div class="muted">${message}</div>`}${children}</div>`;
}

/** Popover menu anchored under a button. */
export function Dropdown({ label, active, children, className }) {
  return html`
    <details class=${cx('dropdown', active && 'active', className)} onToggle=${(e) => {
      if (e.target.open) {
        const close = (ev) => { if (!e.target.contains(ev.target)) { e.target.open = false; document.removeEventListener('mousedown', close); } };
        document.addEventListener('mousedown', close);
      }
    }}>
      <summary>${label}</summary>
      <div class="dropdown-menu">${children}</div>
    </details>`;
}

/** Short beep for "time's up" (no audio files needed). */
export function chime() {
  try {
    const ctx = new AudioContext();
    [880, 1320].forEach((f, i) => {
      const o = ctx.createOscillator(), g = ctx.createGain();
      o.frequency.value = f;
      o.connect(g); g.connect(ctx.destination);
      const t = ctx.currentTime + i * 0.25;
      g.gain.setValueAtTime(0.0001, t);
      g.gain.exponentialRampToValueAtTime(0.3, t + 0.02);
      g.gain.exponentialRampToValueAtTime(0.0001, t + 0.6);
      o.start(t); o.stop(t + 0.65);
    });
  } catch { /* no audio */ }
}

export function notify(title, body) {
  try {
    if (Notification.permission === 'granted') new Notification(title, { body });
    else if (Notification.permission !== 'denied') Notification.requestPermission().then((p) => { if (p === 'granted') new Notification(title, { body }); });
  } catch { /* notifications unavailable */ }
}
